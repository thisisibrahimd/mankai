# frozen_string_literal: true

require "dry/system"

module Mankai
  module Sockets
    # dry-system provider source that registers the socket components. In a Hanami app:
    #
    #   # config/providers/sockets.rb
    #   require "mankai/sockets"
    #
    #   Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
    #     configure do |config|
    #       config.backend = :memory
    #       config.authenticator = lambda do |request, _token_subject|
    #         user_id = request.session[:user_id]
    #         user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
    #       end
    #       config.allowed_origins = :same_origin
    #       config.channels = {"chat" => "channels.chat"}
    #     end
    #   end
    #
    # `start` only builds objects: threads and connections start on the first socket.
    #
    # @api public
    # @since 0.1.0
    class ProviderSource < Dry::System::Provider::Source
      # @api public
      # @since 0.1.0
      setting :backend, default: :memory

      # @api public
      # @since 0.1.0
      setting :authenticator

      # @api public
      # @since 0.1.0
      setting :allow_anonymous, default: false

      # @api public
      # @since 0.1.0
      setting :allowed_origins

      # @api public
      # @since 0.1.0
      setting :token_secret

      # @api public
      # @since 0.1.0
      setting :channels, default: {}

      # @api public
      # @since 0.1.0
      setting :max_frame_size, default: 65_536
      # @api public
      # @since 0.1.0
      setting :max_payload_size, default: 60_000
      # @api public
      # @since 0.1.0
      setting :max_subscriptions, default: 100
      # @api public
      # @since 0.1.0
      setting :max_buffered_bytes, default: 1_048_576
      # @api public
      # @since 0.1.0
      setting :max_connections_per_identity, default: 20
      # @api public
      # @since 0.1.0
      setting :hello_timeout, default: 10
      # @api public
      # @since 0.1.0
      setting :heartbeat_interval, default: 15
      # @api public
      # @since 0.1.0
      setting :executor_threads, default: 4

      # @api public
      # @since 0.1.0
      setting :logger_key, default: "logger"
      # @api public
      # @since 0.1.0
      setting :notifications_key, default: "notifications"
      # @api public
      # @since 0.1.0
      setting :clock, default: -> { Time.now.utc }

      # Registers notification events before `start` so subscribers can attach during boot.
      #
      # @api private
      # @since 0.1.0
      def prepare
        instrumenter = build_instrumenter
        @instrumenter = instrumenter if instrumenter.notifications
      end

      # @api private
      # @since 0.1.0
      def start
        @server_channels = nil
        validate!
        instrumenter = @instrumenter || build_instrumenter
        tokens = build_tokens
        backend = build_backend(instrumenter)
        server = build_server(instrumenter, tokens, backend)
        endpoint = Endpoint.new(
          server: server, origin_policy: OriginPolicy.new(config.allowed_origins), instrumenter: instrumenter
        )

        @server = server
        register "endpoint", endpoint
        register "server", server
        register "broadcaster", Broadcaster.new(
          backend: backend, max_payload_size: config.max_payload_size, instrumenter: instrumenter
        )
        register "backend", backend
        register "channels", server_channels
        register "tokens", tokens if tokens
      end

      # @api private
      # @since 0.1.0
      def stop
        @server&.stop
      end

      private

      # @api private
      # @since 0.1.0
      def build_server(instrumenter, tokens, backend)
        Server.new(
          backend: backend,
          session_dependencies: SessionDependencies.new(
            authentication: Authentication.new(
              authenticator: config.authenticator,
              tokens: tokens,
              allow_anonymous: config.allow_anonymous
            ),
            channels: server_channels
          ),
          limits: build_limits,
          executor_threads: config.executor_threads,
          logger: component(config.logger_key),
          instrumenter: instrumenter,
          clock: config.clock
        )
      end

      # @api private
      # @since 0.1.0
      def server_channels
        @server_channels ||= ChannelMap.new(config.channels, container: target)
      end

      # @api private
      # @since 0.1.0
      def validate!
        validate_auth_and_origins!
        validate_channels_and_secret!
        validate_runtime_options!
      end

      # @api private
      # @since 0.1.0
      def validate_auth_and_origins!
        if config.allowed_origins.nil?
          raise ConfigurationError,
            "config.allowed_origins is required: use :same_origin or an Array of origin patterns"
        end
        if config.authenticator.nil? && !config.allow_anonymous
          raise ConfigurationError,
            "config.authenticator is required unless config.allow_anonymous is true"
        end
        return if config.authenticator.nil? || config.authenticator.respond_to?(:call)

        raise ConfigurationError, "config.authenticator must respond to #call"
      end

      # @api private
      # @since 0.1.0
      def validate_channels_and_secret!
        unless config.channels.is_a?(Hash) && !config.channels.empty?
          raise ConfigurationError, "config.channels is required and must be a non-empty Hash"
        end
        return if config.token_secret.nil?
        return if config.token_secret.is_a?(String) && config.token_secret.bytesize >= Tokens::MIN_SECRET_BYTES

        raise ConfigurationError,
          "config.token_secret must be a String of at least #{Tokens::MIN_SECRET_BYTES} bytes"
      end

      # @api private
      # @since 0.1.0
      def validate_runtime_options!
        return if config.executor_threads.is_a?(Integer) && config.executor_threads.positive?

        raise ConfigurationError, "config.executor_threads must be a positive Integer"
      end

      # @api private
      # @since 0.1.0
      def component(key)
        target[key] if target.key?(key)
      end

      # @api private
      # @since 0.1.0
      def build_instrumenter
        Instrumenter.new(component(config.notifications_key))
      end

      # @api private
      # @since 0.1.0
      def build_tokens
        return nil unless config.token_secret

        Tokens.new(secret: config.token_secret, clock: config.clock)
      end

      # @api private
      # @since 0.1.0
      def build_limits
        Limits.new(
          max_frame_size: config.max_frame_size,
          max_payload_size: config.max_payload_size,
          max_subscriptions: config.max_subscriptions,
          max_buffered_bytes: config.max_buffered_bytes,
          max_connections_per_identity: config.max_connections_per_identity,
          hello_timeout: config.hello_timeout,
          heartbeat_interval: config.heartbeat_interval
        )
      rescue ArgumentError => exception
        raise ConfigurationError, exception.message
      end

      # @api private
      # @since 0.1.0
      def build_backend(instrumenter)
        return Backends::Memory.new if config.backend == :memory
        return config.backend if config.backend.respond_to?(:publish)
        return config.backend.call(context(instrumenter)) if config.backend.respond_to?(:call)

        raise ConfigurationError,
          "config.backend must be :memory, a backend object, or a factory such as " \
          "Mankai::Sockets::SQL.backend(...)"
      end

      # @api private
      # @since 0.1.0
      def context(instrumenter)
        Context.new(
          container: target,
          instrumenter: instrumenter,
          logger: component(config.logger_key),
          clock: config.clock,
          executor_threads: config.executor_threads
        )
      end
    end
  end
end
