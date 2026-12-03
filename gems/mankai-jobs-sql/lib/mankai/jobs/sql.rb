# frozen_string_literal: true

require "sequel"
require "zeitwerk"
require "mankai/jobs"

module Mankai
  module Jobs
    # SQL backend for mankai-jobs.
    #
    # @api public
    # @since 0.1.0
    module SQL
      # @api private
      # @since 0.1.0
      def self.gem_loader
        @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
          root = File.expand_path("../..", __dir__)
          loader.tag = "mankai-jobs-sql"
          loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-jobs-sql.rb")
          loader.push_dir(root)
          loader.ignore(
            "#{root}/mankai-jobs-sql.rb",
            # Loaded by Hanami's webconsole, before this gem may be.
            "#{root}/mankai/jobs/sql/{hanami_diagnostics,version}.rb",
            "#{root}/mankai/jobs/sql/templates"
          )
          loader.inflector.inflect("sql" => "SQL")
        end
      end

      gem_loader.setup
      require_relative "sql/version"

      # A backend factory for the provider:
      #
      #   config.backend = Mankai::Jobs::SQL.backend(workers: [{queues: ["*"], threads: 3}])
      #
      # See Options for everything you can pass.
      #
      # @api public
      # @since 0.1.0
      def self.backend(**options)
        ->(context) { Factory.call(context, **options) }
      end
    end

    # Backs `hanami jobs install --backend=sql` when the hanami CLI is loaded.
    CLI.installers[:sql] = SQL::Factory.method(:install) if defined?(CLI.installers)
  end
end
