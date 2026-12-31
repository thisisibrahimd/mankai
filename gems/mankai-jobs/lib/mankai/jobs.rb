# frozen_string_literal: true

require "dry/system"
require "zeitwerk"

module Mankai
  # Background jobs for Hanami apps. See README.md.
  #
  # @api public
  # @since 0.1.0
  module Jobs
    # @api private
    # @since 0.1.0
    def self.gem_loader
      @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
        root = File.expand_path("..", __dir__)
        loader.tag = "mankai-jobs"
        loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-jobs.rb")
        loader.push_dir(root)
        loader.ignore(
          "#{root}/mankai-jobs.rb",
          # Required below, or only when needed (the CLI by the hanami CLI, testing by test suites).
          "#{root}/mankai/jobs/{cli,errors,testing,version}.rb",
          "#{root}/mankai/jobs/testing"
        )
        loader.inflector.inflect("cli" => "CLI")
      end
    end

    gem_loader.setup
    require_relative "jobs/errors"
    require_relative "jobs/version"

    Dry::System.register_provider_source(:jobs, group: :mankai_jobs, source: ProviderSource)
  end
end

# The hanami CLI requires gems in the :cli group after loading its own commands.
require_relative "jobs/cli" if defined?(Hanami::CLI::Commands::App::Command)
