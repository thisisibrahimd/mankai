# frozen_string_literal: true

require "uri"

module Mankai
  module Sockets
    # Checks the Origin header of an upgrade request. Origins are parsed once, at construction:
    # an exact origin, or a wildcard for subdomains such as "https://*.example.com". There is no
    # "allow all" value and a missing Origin is never allowed.
    #
    # @api private
    # @since 0.1.0
    class OriginPolicy
      # @api private
      # @since 0.1.0
      DEFAULT_PORTS = {"http" => 80, "https" => 443}.freeze
      # @api private
      # @since 0.1.0
      WILDCARD = /\A(?<scheme>https?):\/\/\*\.(?<host>[a-z0-9.-]+)(?::(?<port>\d+))?\z/

      # @param allowed [:same_origin, Array<String>] from config.allowed_origins
      #
      # @api private
      # @since 0.1.0
      def initialize(allowed)
        @same_origin = allowed == :same_origin
        @origins = if @same_origin
                     []
                   elsif allowed.is_a?(Array) && allowed.all? { |pattern| pattern.is_a?(String) }
                     allowed.map { |pattern| parse_pattern(pattern) }
                   else
                     raise ConfigurationError,
                       "config.allowed_origins must be :same_origin or an Array of origin patterns; " \
                       "allowing every origin is not supported"
                   end
      end

      # @param request [Rack::Request] the upgrade request
      # @return [Boolean] whether its Origin is allowed
      #
      # @api private
      # @since 0.1.0
      def allowed?(request)
        origin = parse(request.get_header("HTTP_ORIGIN"))
        return false unless origin

        if @same_origin
          origin == parse(request.base_url)
        else
          @origins.any? { |pattern| matches?(pattern, origin) }
        end
      end

      private

      # @api private
      # @since 0.1.0
      def parse(text)
        uri = URI.parse(text.to_s)
        return nil unless valid_uri?(uri)

        [uri.scheme, uri.host.downcase, uri.port || DEFAULT_PORTS.fetch(uri.scheme)]
      rescue URI::InvalidURIError
        nil
      end

      # @api private
      # @since 0.1.0
      def valid_uri?(uri)
        return false unless DEFAULT_PORTS.key?(uri.scheme) && valid_host?(uri)
        return false if uri.path && !uri.path.empty? && uri.path != "/"

        !uri.query && !uri.fragment && !uri.userinfo
      end

      # @api private
      # @since 0.1.0
      def valid_host?(uri)
        uri.host.is_a?(String) && !uri.host.empty?
      end

      # @api private
      # @since 0.1.0
      def parse_pattern(pattern)
        match = WILDCARD.match(pattern)
        if match
          raise ConfigurationError, "invalid origin pattern #{pattern.inspect}" unless match[:host].include?(".")

          port = match[:port]&.to_i || DEFAULT_PORTS.fetch(match[:scheme])
          return [true, match[:scheme], match[:host].downcase, port]
        end

        parsed = parse_exact(pattern)
        raise ConfigurationError, "invalid origin pattern #{pattern.inspect}" unless parsed

        [false, *parsed]
      end

      # @api private
      # @since 0.1.0
      def parse_exact(pattern)
        return nil if pattern.include?("*")

        parse(pattern)
      end

      # @api private
      # @since 0.1.0
      def matches?(pattern, origin)
        wildcard, scheme, host, port = pattern
        return false unless origin[0] == scheme && origin[2] == port

        wildcard ? origin[1].end_with?(".#{host}") : origin[1] == host
      end
    end
  end
end
