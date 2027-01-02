# frozen_string_literal: true

require "rack"
require "securerandom"

module Mankai
  module Sockets
    # Builds the transport, mailbox and protocol state machine for one accepted connection.
    #
    # @api private
    # @since 0.1.0
    class SessionFactory
      # @api private
      # @since 0.1.0
      def initialize(executor:, reactor:, authentication:, channels:, hub:, sessions:, limits:,
                     instrumenter:, clock:)
        @executor = executor
        @reactor = reactor
        @authentication = authentication
        @channels = channels
        @hub = hub
        @sessions = sessions
        @limits = limits
        @instrumenter = instrumenter
        @clock = clock
      end

      # @api private
      # @since 0.1.0
      def call(io, env)
        socket = Transport::Socket.new(io: io, env: env, reactor: @reactor, limits: @limits)
        refresh_interest = -> { socket.update_read_interest }
        mailbox = Mailbox.new(
          executor: @executor,
          high_water: @limits.max_buffered_bytes,
          on_high_water: refresh_interest,
          on_low_water: refresh_interest
        )
        session = Session.new(
          id: SecureRandom.uuid,
          socket: socket,
          mailbox: mailbox,
          request: Rack::Request.new(env),
          authentication: @authentication,
          channels: @channels,
          hub: @hub,
          sessions: @sessions,
          limits: @limits,
          instrumenter: @instrumenter,
          clock: @clock
        )
        # Registered before the handshake, so the reactor's ticks reach it: a connection that
        # never says hello is closed by the hello timeout.
        @sessions.add(session)
        socket.start(session)
        session
      end
    end
  end
end
