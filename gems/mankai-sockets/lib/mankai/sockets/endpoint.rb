# frozen_string_literal: true

require "rack"
require "websocket/driver"

module Mankai
  module Sockets
    # Rack app mounted in the app's routes. It checks the request before handing the hijacked
    # socket to the server.
    #
    # @api public
    # @since 0.1.0
    class Endpoint
      # @api private
      # @since 0.1.0
      def initialize(server:, origin_policy:, instrumenter:)
        @server = server
        @origin_policy = origin_policy
        @instrumenter = instrumenter
      end

      # @param env [Hash] Rack env
      # @return [Array] Rack response
      #
      # @api public
      # @since 0.1.0
      def call(env)
        return [426, {"upgrade" => "websocket"}, ["Upgrade Required"]] unless WebSocket::Driver.websocket?(env)

        request = Rack::Request.new(env)
        return forbidden(request) unless @origin_policy.allowed?(request)
        return [400, {}, ["Bad Request"]] unless offered_subprotocol?(request)

        unless env["rack.hijack?"]
          return [501, {}, ["Not Implemented"]]
        end

        adopt_io(env["rack.hijack"].call, env)
        [-1, {}, []]
      end

      private

      # @api private
      # @since 0.1.1
      def adopt_io(io, env)
        @server.adopt(io, env)
      rescue StandardError
        close_io(io)
        raise
      end

      # @api private
      # @since 0.1.1
      def close_io(io)
        io.close if io.respond_to?(:close) && !(io.respond_to?(:closed?) && io.closed?)
      rescue IOError, SystemCallError
        nil
      end

      # @api private
      # @since 0.1.0
      def forbidden(request)
        @instrumenter.instrument(:reject, origin: request.get_header("HTTP_ORIGIN"), reason: :origin)
        [403, {}, ["Forbidden"]]
      end

      # @api private
      # @since 0.1.0
      def offered_subprotocol?(request)
        offered = request.get_header("HTTP_SEC_WEBSOCKET_PROTOCOL").to_s.split(",").map(&:strip)
        offered.include?(Protocol::SUBPROTOCOL)
      end
    end
  end
end
