# frozen_string_literal: true

module Mankai
  module Sockets
    # The shared collaborators every session needs. Passed to Server as one argument so its
    # constructor does not grow with each new dependency.
    #
    # @api private
    # @since 0.1.0
    SessionDependencies = Data.define(:authentication, :channels) do
      # @api private
      # @since 0.1.0
      def initialize(authentication:, channels:)
        super
        freeze
      end
    end
  end
end
