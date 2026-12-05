# frozen_string_literal: true

require "dry/system"
require "zeitwerk"

module Mankai
  # Websockets for Hanami apps: a wire protocol, channels, a Rack endpoint and swappable
  # backends. See README.md and PROTOCOL.md.
  #
  # @api public
  # @since 0.1.0
  module Sockets
    # @api private
    # @since 0.1.0
    def self.gem_loader
      @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
        root = File.expand_path("..", __dir__)
        loader.tag = "mankai-sockets"
        loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-sockets.rb")
        loader.push_dir(root)
        loader.ignore(
          "#{root}/mankai-sockets.rb",
          # Required here, or only when needed (the CLI by the Hanami CLI, testing by test suites).
          "#{root}/mankai/sockets/{errors,version,cli,testing}.rb",
          "#{root}/mankai/sockets/testing"
        )
        loader.inflector.inflect("cli" => "CLI")
      end
    end

    gem_loader.setup
    require_relative "sockets/errors"
    require_relative "sockets/version"

    Dry::System.register_provider_source(:sockets, group: :mankai_sockets, source: ProviderSource)
  end
end

# The Hanami CLI requires gems in the :cli group after loading its own commands.
require_relative "sockets/cli" if defined?(Hanami::CLI::Commands::App::Command)
