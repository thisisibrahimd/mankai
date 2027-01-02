# frozen_string_literal: true

require "dry/monads"

module SocketsSpecHelpers
  # Fakes for session specs. They record calls and never touch an executor or a network.
  #
  # @api private
  # @since 0.1.0
  module Fakes
    # @api private
    # @since 0.1.0
    class Socket
      attr_reader :frames, :closes, :pings

      def initialize
        @frames = []
        @closes = []
        @pings = 0
        @closed = false
      end

      def send_text(text)
        @frames << text
      end

      def close(close_code)
        @closed = true
        @closes << close_code
      end

      def ping
        @pings += 1
      end

      def closed?
        @closed
      end
    end

    # @api private
    # @since 0.1.0
    class Mailbox
      def post(bytes: 0, &block)
        _ = bytes
        block.call
        true
      end

      def post_bounded(bytes:, max_bytes:, &block)
        return false if bytes > max_bytes

        block.call
        true
      end

      def paused?
        false
      end
    end

    # @api private
    # @since 0.1.0
    class Hub
      attr_reader :added, :removed, :removed_streams

      def initialize
        @added = []
        @removed = []
        @removed_streams = []
      end

      def add(session, streams)
        @added << [session, streams]
      end

      def remove(session, names = nil)
        @removed << session
        @removed_streams << names
      end
    end

    # @api private
    # @since 0.1.0
    class Sessions
      def initialize
        @items = {}
      end

      def add(session)
        @items[session.id] = session
      end

      def remove(session)
        @items.delete(session.id)
      end

      def claim(session, key, max)
        return false if @items.values.count { |other| other.identity_key == key } >= max

        add(session)
        true
      end
    end

    # @api private
    # @since 0.1.0
    class Instrumenter
      attr_reader :events

      def initialize
        @events = []
      end

      def instrument(name, payload = {})
        @events << [name, payload]
        yield if block_given?
      end
    end

    # @api private
    # @since 0.1.0
    class Authentication
      include Dry::Monads[:result]

      def initialize(identity: Mankai::Sockets::Identity.new(key: "user:1"), failure: nil)
        @identity = identity
        @failure = failure
      end

      def call(_request, _token, _session_id)
        @failure ? Failure(@failure) : Success(@identity)
      end
    end

    # @api private
    # @since 0.1.0
    class Channels
      include Dry::Monads[:result]

      def initialize(channel)
        @channel = channel
      end

      def fetch(name)
        name == "chat" ? Success(@channel) : Failure(:unknown_channel)
      end
    end
  end
end
