# frozen_string_literal: true

require "sequel"
require "zeitwerk"
require "mankai/sockets"

module Mankai
  module Sockets
    # SQL backend for mankai-sockets: broadcasts travel between processes through a table.
    #
    # @api public
    # @since 0.1.0
    module SQL
      # @api private
      # @since 0.1.0
      def self.gem_loader
        @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
          root = File.expand_path("../..", __dir__)
          loader.tag = "mankai-sockets-sql"
          loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-sockets-sql.rb")
          loader.push_dir(root)
          loader.ignore(
            "#{root}/mankai-sockets-sql.rb",
            # Loaded by Hanami's webconsole, before this gem may be.
            "#{root}/mankai/sockets/sql/{hanami_diagnostics,version}.rb",
            "#{root}/mankai/sockets/sql/templates"
          )
          loader.inflector.inflect("sql" => "SQL")
        end
      end

      gem_loader.setup
      require_relative "sql/version"

      # A factory for the provider's `backend` setting.
      #
      # @param options [Hash] see Options
      # @return [Proc] called with the provider's Context
      #
      # @api public
      # @since 0.1.0
      def self.backend(**options)
        ->(context) { Factory.call(context, **options) }
      end
    end
  end
end
