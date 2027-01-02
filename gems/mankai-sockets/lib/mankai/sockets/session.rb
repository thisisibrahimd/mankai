# frozen_string_literal: true

require "dry/monads"

module Mankai
  module Sockets
    # The protocol state machine for one connection. Every public entry point only posts to the
    # mailbox; all state changes happen there, one command at a time.
    #
    # @api private
    # @since 0.1.0
    class Session
      include Dry::Monads[:result]

      # @api private
      # @since 0.1.0
      attr_reader :id

      # @api private
      # @since 0.1.0
      def identity_key
        @identity&.key
      end

      # @api private
      # @since 0.1.0
      def initialize(id:, socket:, mailbox:, request:, authentication:, channels:, hub:, sessions:,
                     limits:, instrumenter:, clock:)
        @id = id
        @socket = socket
        @mailbox = mailbox
        @request = request
        @authentication = authentication
        @channels = channels
        @hub = hub
        @sessions = sessions
        @limits = limits
        @instrumenter = instrumenter
        @clock = clock
        @subscriptions = Subscriptions.new
        @state = :awaiting_hello
        @created_at = clock.call
        @last_seen_at = @created_at
        @last_ping_at = @created_at
        @identity = nil
        @slow_mutex = Mutex.new
        @closing_slow = false
      end

      # Minimum byte cost charged per queued inbound/broadcast entry so 0-byte frames cannot
      # bypass Mailbox backpressure.
      #
      # @api private
      # @since 0.1.1
      ENTRY_OVERHEAD = 64
      private_constant :ENTRY_OVERHEAD

      # @return [Boolean]
      #
      # @api private
      # @since 0.1.1
      def read_paused?
        @mailbox.paused?
      end

      # @api private
      # @since 0.1.0
      def text_received(text)
        post(bytes: text.bytesize + ENTRY_OVERHEAD) { handle_text(text) }
      end

      # @api private
      # @since 0.1.0
      def socket_closed(code)
        post { finish(CloseCode.new(code: code, reason: "closed")) }
      end

      # @api private
      # @since 0.1.0
      def broadcast_received(broadcast)
        return if closing_slow?

        accepted = @mailbox.post_bounded(
          bytes: broadcast.payload.bytesize + ENTRY_OVERHEAD,
          max_bytes: @limits.max_buffered_bytes
        ) do
          deliver(broadcast) unless @state == :closed
        end
        return if accepted

        close_slow_consumer
      end

      # @api private
      # @since 0.1.0
      def clock_ticked(now)
        post { tick(now) }
      end

      # @api private
      # @since 0.1.0
      def close_requested(close_code)
        post { finish(close_code) }
      end

      private

      # @api private
      # @since 0.1.0
      def post(bytes: 0, &block)
        @mailbox.post(bytes: bytes) do
          block.call unless @state == :closed
        end
      end

      # @api private
      # @since 0.1.1
      def closing_slow?
        @slow_mutex.synchronize { @closing_slow }
      end

      # @api private
      # @since 0.1.1
      def close_slow_consumer
        first = @slow_mutex.synchronize do
          next false if @closing_slow

          @closing_slow = true
        end
        return unless first

        @socket.close(CloseCode::SLOW_CONSUMER)
        close_requested(CloseCode::SLOW_CONSUMER)
      end

      # @api private
      # @since 0.1.0
      def handle_text(text)
        @last_seen_at = @clock.call
        result = Protocol.decode(text)
        return finish(result.failure) if result.failure?

        frame = result.value!
        return finish(CloseCode::INVALID_FRAME) if @state == :awaiting_hello && !frame.is_a?(Frames::Hello)

        case frame
        in Frames::Hello then hello(frame)
        in Frames::Subscribe then subscribe(frame)
        in Frames::Unsubscribe then unsubscribe(frame)
        in Frames::Action then action(frame)
        in Frames::Ping then send_frame("pong")
        in Frames::Pong then nil
        end
      end

      # @api private
      # @since 0.1.0
      def hello(frame)
        return finish(CloseCode::DUPLICATE_HELLO) unless @state == :awaiting_hello

        result = @authentication.call(@request, frame.token, @id) do |exception|
          report(exception)
        end
        return finish(result.failure) if result.failure?

        identity = result.value!
        unless @sessions.claim(self, identity.key, @limits.max_connections_per_identity)
          return finish(CloseCode::TOO_MANY_CONNECTIONS)
        end

        @identity = identity
        @state = :open
        send_frame("welcome", session_id: @id)
        @instrumenter.instrument(:connect, session_id: @id, identity_key: identity.key)
      end

      # @api private
      # @since 0.1.0
      def subscribe(frame)
        return finish(CloseCode::DUPLICATE_ID) if @subscriptions.key?(frame.id)
        if @subscriptions.size >= @limits.max_subscriptions
          return finish(CloseCode::TOO_MANY_SUBSCRIPTIONS)
        end

        channel = resolve_channel(frame)
        params = channel && validated_params(channel, frame)
        return unless channel && params

        subscription = Subscription.new(
          id: frame.id, channel: frame.channel, params: params, identity: @identity, session_id: @id
        )
        accepted = channel.subscribe(subscription)
        return reject(frame.id, "unauthorized") if accepted.failure?

        accept_subscription(channel, subscription, accepted.value!)
      rescue StandardError => exception
        report(exception)
        reject(frame.id, "unauthorized")
      end

      # The channel has accepted the subscription: register it, or undo the channel's subscribe
      # when that fails.
      #
      # @api private
      # @since 0.1.0
      def accept_subscription(channel, subscription, result)
        return if register_subscription(subscription, result)

        unsubscribe_channel(subscription, channel)
      rescue StandardError => exception
        report(exception)
        drop_subscription(subscription.id)
        unsubscribe_channel(subscription, channel)
        reject(subscription.id, "internal")
      end

      # @api private
      # @since 0.1.0
      def resolve_channel(frame)
        result = @channels.fetch(frame.channel)
        return result.value! if result.success?

        reject(frame.id, "invalid")
        nil
      end

      # @api private
      # @since 0.1.0
      def validated_params(channel, frame)
        result = channel.validate_params(frame.params)
        return result.value! if result.success?

        reject(frame.id, "invalid")
        nil
      end

      # @return [Boolean] false when the channel's result was rejected
      #
      # @api private
      # @since 0.1.0
      def register_subscription(subscription, result)
        return false unless valid_result?(subscription, result)

        streams = result[:streams]
        data = result[:data]

        @subscriptions.add(subscription.with(streams: streams))
        @hub.add(self, streams)
        fields = {id: subscription.id}
        fields[:data] = data if data
        send_frame("subscribed", **fields)
        @instrumenter.instrument(:subscribe, session_id: @id, channel: subscription.channel,
          subscription_id: subscription.id)
        true
      end

      # Checks the channel's subscribe result, rejecting the subscription when it is invalid.
      #
      # @api private
      # @since 0.1.0
      def valid_result?(subscription, result)
        streams = result.is_a?(Hash) ? result[:streams] : nil
        unless streams.is_a?(Array) && streams.all? { |stream| stream.is_a?(Stream) }
          reject(subscription.id, "invalid")
          return false
        end

        data = result[:data]
        return true unless data && JSON.generate(data).bytesize > @limits.max_payload_size

        report(ArgumentError.new("subscribed data is too large"))
        reject(subscription.id, "internal")
        false
      end

      # Removes a subscription and stops listening on the streams no other subscription uses.
      #
      # @return [Subscription, nil]
      #
      # @api private
      # @since 0.1.0
      def drop_subscription(id)
        subscription = @subscriptions.remove(id)
        return unless subscription

        in_use = []
        @subscriptions.each { |remaining| in_use.concat(remaining.streams.map(&:name)) }
        unused = subscription.streams.map(&:name) - in_use
        @hub.remove(self, unused) if unused.any?
        subscription
      end

      # @api private
      # @since 0.1.0
      def unsubscribe(frame)
        return unless @subscriptions.key?(frame.id)

        subscription = drop_subscription(frame.id)
        return unless subscription

        unsubscribe_channel(subscription)
        @instrumenter.instrument(:unsubscribe, session_id: @id, subscription_id: frame.id)
      end

      # @api private
      # @since 0.1.0
      def action(frame)
        return reply_error(frame, "invalid") unless @subscriptions.key?(frame.id)

        subscription = @subscriptions.fetch(frame.id)
        channel = @channels.fetch(subscription.channel)
        return reply_error(frame, "invalid") if channel.failure?

        result = channel.value!.receive(subscription, Message.new(name: frame.name, data: frame.data, ref: frame.ref))
        reply_to_action(subscription, frame, result)
      rescue StandardError => exception
        report(exception)
        instrument_action(subscription, frame, :error) if subscription
        reply_error(frame, "internal")
      end

      # @api private
      # @since 0.1.0
      def reply_to_action(subscription, frame, result)
        if result.success?
          instrument_action(subscription, frame, :success)
          reply_ack(frame, result.value!)
        else
          instrument_action(subscription, frame, :failure)
          reply_error(frame, "unauthorized")
        end
      end

      # @api private
      # @since 0.1.0
      def instrument_action(subscription, frame, outcome)
        @instrumenter.instrument(:action, session_id: @id, channel: subscription.channel,
          subscription_id: subscription.id, action: frame.name, outcome: outcome)
      end

      # @api private
      # @since 0.1.0
      def deliver(broadcast)
        @subscriptions.each do |subscription|
          next unless subscription.streams.any? { |stream| stream.name == broadcast.stream }

          @socket.send_text(Protocol.encode_message(
            id: subscription.id, stream_id: broadcast.stream, payload: broadcast.payload
          ))
        end
      end

      # @api private
      # @since 0.1.0
      def tick(now)
        if @state == :awaiting_hello
          finish(CloseCode::HELLO_TIMEOUT) if now - @created_at >= @limits.hello_timeout
          return
        end
        return finish(CloseCode::IDLE) if now - @last_seen_at >= 2 * @limits.heartbeat_interval
        return if now - @last_ping_at < @limits.heartbeat_interval

        @last_ping_at = now
        send_frame("ping")
        @socket.ping
      end

      # @api private
      # @since 0.1.0
      def finish(close_code)
        @state = :closed
        @subscriptions.each { |subscription| unsubscribe_channel(subscription) }
      ensure
        cleanup_session(close_code)
      end

      # @api private
      # @since 0.1.1
      def cleanup_session(close_code)
        @hub.remove(self)
      ensure
        close_session_transport(close_code)
      end

      # @api private
      # @since 0.1.1
      def close_session_transport(close_code)
        @sessions.remove(self)
      ensure
        begin
          @socket.close(close_code) unless @socket.closed?
        ensure
          @instrumenter.instrument(:disconnect, session_id: @id, identity_key: @identity&.key,
            code: close_code.code)
        end
      end

      # @api private
      # @since 0.1.0
      def unsubscribe_channel(subscription, channel = nil)
        channel ||= @channels.fetch(subscription.channel).value_or(nil)
        return unless channel

        channel.unsubscribe(subscription)
      rescue StandardError => exception
        report(exception)
      end

      # @api private
      # @since 0.1.0
      def send_frame(type, **fields)
        @socket.send_text(Protocol.encode(type, **fields))
      end

      # @api private
      # @since 0.1.0
      def reject(id, reason)
        send_frame("rejected", id: id, reason: reason)
        @instrumenter.instrument(:reject, session_id: @id, subscription_id: id, reason: reason)
      end

      # @api private
      # @since 0.1.0
      def reply_ack(frame, value)
        return unless frame.ref

        fields = {ref: frame.ref}
        if value.is_a?(Hash) && !value[:data].nil?
          if JSON.generate(value[:data]).bytesize > @limits.max_payload_size
            report(ArgumentError.new("ack data is too large"))
            return reply_error(frame, "internal")
          end
          fields[:data] = value[:data]
        end
        send_frame("ack", **fields)
      end

      # @api private
      # @since 0.1.0
      def reply_error(frame, reason)
        return unless frame.ref

        send_frame("error", ref: frame.ref, reason: reason)
      end

      # @api private
      # @since 0.1.0
      def report(exception)
        @instrumenter.instrument(:error, session_id: @id, exception: exception)
      end
    end
  end
end
