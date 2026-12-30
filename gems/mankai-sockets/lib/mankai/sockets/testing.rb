# frozen_string_literal: true

require "dry/monads"
require "mankai/sockets"

module Mankai
  module Sockets
    # Helpers for app specs. Plain Ruby: no test framework is needed to load this file.
    #
    # @api public
    # @since 0.1.0
    module Testing
      # Builds subscriptions and messages to call a channel's methods directly.
      #
      # @api public
      # @since 0.1.0
      module Channels
        # @api public
        # @since 0.1.0
        def subscription_for(params: {}, identity: Identity.new(key: "test"), id: "s1", channel: "test")
          Subscription.new(id: id, channel: channel, params: params, identity: identity)
        end

        # @api public
        # @since 0.1.0
        def message(name, data = {}, ref: nil, **fields)
          data = fields if data.empty? && fields.any?
          Message.new(name: name, data: data, ref: ref)
        end
      end

      # A broadcaster that records broadcasts instead of sending them.
      #
      # @api public
      # @since 0.1.0
      class RecordingBroadcaster
        include Dry::Monads[:result]

        # @api public
        # @since 0.1.0
        def initialize
          @mutex = Mutex.new
          @broadcasts = []
        end

        # @api public
        # @since 0.1.0
        def broadcasts
          @mutex.synchronize { @broadcasts.dup }
        end

        # @api public
        # @since 0.1.0
        def call(stream, data)
          count = @mutex.synchronize do
            @broadcasts << [stream, data]
            @broadcasts.length
          end
          Success(count)
        end
      end

      # Matcher for a RecordingBroadcaster. Returned by `have_broadcast`. The data may be a Hash,
      # compared with `==`, or anything that responds to `===`, such as RSpec's
      # `a_hash_including(body: "hi")`.
      #
      # @api public
      # @since 0.1.0
      class HaveBroadcast
        # @api public
        # @since 0.1.0
        def initialize(stream, data)
          @stream = stream
          @data = data
        end

        # @api public
        # @since 0.1.0
        def matches?(broadcaster)
          @broadcaster = broadcaster
          broadcaster.broadcasts.any? do |stream, data|
            stream.name == @stream.name && (@data.nil? || @data === data) # rubocop:disable Style/CaseEquality
          end
        end

        # @api public
        # @since 0.1.0
        def description
          "broadcast to #{expected}"
        end

        # @api public
        # @since 0.1.0
        def failure_message
          "expected #{expected} to be broadcast, " \
            "got #{@broadcaster.broadcasts.map { |stream, data| [stream.name, data] }.inspect}"
        end

        # @api public
        # @since 0.1.0
        def failure_message_when_negated
          "expected #{expected} not to be broadcast"
        end

        private

        # @api private
        # @since 0.1.0
        def expected
          data = @data.respond_to?(:description) ? @data.description : @data.inspect
          "#{@stream.name.inspect}#{" with #{data}" if @data}"
        end
      end

      # `have_broadcast` and `assert_broadcast` as instance methods, for RSpec example groups and
      # Minitest tests:
      #
      #   include Mankai::Sockets::Testing::Matchers
      #   expect(broadcaster).to have_broadcast(stream, body: "hi")
      #
      # @api public
      # @since 0.1.0
      module Matchers
        # @api public
        # @since 0.1.0
        def have_broadcast(stream, data = nil, **fields)
          Testing.have_broadcast(stream, data || (fields.empty? ? nil : fields))
        end

        # @api public
        # @since 0.1.0
        def assert_broadcast(broadcaster, stream, data = nil, **fields)
          Testing.assert_broadcast(broadcaster, stream, data || (fields.empty? ? nil : fields))
        end
      end

      # @api public
      # @since 0.1.0
      def self.have_broadcast(stream, data = nil)
        HaveBroadcast.new(stream, data)
      end

      # Minitest assertion for the same contract. Raises Minitest::Assertion (a test failure)
      # when Minitest is loaded, and RuntimeError otherwise.
      #
      # @api public
      # @since 0.1.0
      def self.assert_broadcast(broadcaster, stream, data = nil)
        matcher = HaveBroadcast.new(stream, data)
        return true if matcher.matches?(broadcaster)

        failure = defined?(::Minitest::Assertion) ? ::Minitest::Assertion : RuntimeError
        raise failure, matcher.failure_message
      end
    end
  end
end
