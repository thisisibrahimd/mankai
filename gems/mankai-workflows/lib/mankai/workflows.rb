# frozen_string_literal: true

require "dry/system"
require "zeitwerk"

module Mankai
  # Durable workflows for Hanami apps, built on mankai-jobs. See README.md.
  #
  # @api public
  # @since 0.1.0
  module Workflows
    # Default queue for workflow engine jobs (workflow tasks, timers, watchdogs, cleanup).
    #
    # @api public
    # @since 0.1.0
    DEFAULT_QUEUE = "mankai-workflows"

    # Default priority for workflow task jobs so they run ahead of default-priority jobs.
    #
    # @api public
    # @since 0.1.0
    DEFAULT_TASK_PRIORITY = -10

    # Mapping of library job names to container component keys for `config.library_jobs` on the
    # jobs provider.
    #
    # @api public
    # @since 0.1.0
    LIBRARY_JOBS = {
      "mankai.workflows.task" => "workflows.jobs.workflow_task",
      "mankai.workflows.activity_task" => "workflows.jobs.activity_task",
      "mankai.workflows.timer_fired" => "workflows.jobs.timer_fired",
      "mankai.workflows.activity_watchdog" => "workflows.jobs.activity_watchdog",
      "mankai.workflows.cleanup" => "workflows.jobs.cleanup"
    }.freeze

    # @api private
    # @since 0.1.0
    def self.gem_loader
      @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
        root = File.expand_path("..", __dir__)
        loader.tag = "mankai-workflows"
        loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-workflows.rb")
        loader.push_dir(root)
        loader.ignore(
          "#{root}/mankai-workflows.rb",
          # Required here, or only when needed (the CLI by the Hanami CLI, testing by test suites).
          "#{root}/mankai/workflows/{cli,errors,testing,version}.rb",
          "#{root}/mankai/workflows/testing"
        )
        loader.inflector.inflect("cli" => "CLI", "ids" => "IDs")
      end
    end

    gem_loader.setup
    require_relative "workflows/errors"
    require_relative "workflows/version"

    Dry::System.register_provider_source(:workflows, group: :mankai_workflows, source: ProviderSource)
  end
end

# The Hanami CLI requires gems in the :cli group after loading its own commands.
require_relative "workflows/cli" if defined?(Hanami::CLI::Commands::App::Command)
