# frozen_string_literal: true

require "sequel"
require "zeitwerk"
require "mankai/workflows"

module Mankai
  module Workflows
    # SQL store adapter for mankai-workflows.
    #
    # @api public
    # @since 0.1.0
    module SQL
      # @api private
      # @since 0.1.0
      def self.gem_loader
        @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
          root = File.expand_path("../..", __dir__)
          loader.tag = "mankai-workflows-sql"
          loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-workflows-sql.rb")
          loader.push_dir(root)
          loader.ignore(
            "#{root}/mankai-workflows-sql.rb",
            # Loaded by Hanami's webconsole, before this gem may be.
            "#{root}/mankai/workflows/sql/{hanami_diagnostics,version}.rb",
            "#{root}/mankai/workflows/sql/templates"
          )
          loader.inflector.inflect("sql" => "SQL")
        end
      end

      gem_loader.setup
      require_relative "sql/version"

      # Builds a {Store} attached to `db` (typically `jobs_backend.transaction_database`).
      #
      # @param db [Sequel::Database]
      # @param table_prefix [String]
      # @param codec [#encode, #decode, nil] optional payload codec
      # @return [Store]
      #
      # @api public
      # @since 0.1.0
      def self.store(db:, table_prefix: Tables::DEFAULT_PREFIX, codec: nil)
        Store.new(db: db, table_prefix: table_prefix, codec: codec)
      end
    end

    # Backs `hanami workflows install` when the Hanami CLI is loaded.
    CLI.installers[:sql] = SQL::Migration.method(:install) if defined?(CLI.installers)
  end
end
