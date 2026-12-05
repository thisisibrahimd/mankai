# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  class Cache
    module SQL
      # Renders mankai-cache-sql's migration, and installs it into an app.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        NAME = "create_mankai_cache_entries"

        # @api private
        # @since 0.1.0
        TEMPLATE = File.join(__dir__, "templates", "create_cache_entries.rb.erb")

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"] the object whose .migration builds it.
        #   Hanami apps use ROM::SQL; plain Sequel projects use Sequel.
        #
        # @api public
        # @since 0.1.0
        def render(table: Store::DEFAULT_TABLE, migration_dsl: "ROM::SQL")
          ERB.new(File.read(TEMPLATE), trim_mode: "-").result_with_hash(table: table, migration_dsl: migration_dsl)
        end

        # Writes the migration into config/db/migrate, unless the app has it already.
        #
        # @param gateway [Symbol, String, nil] a Hanami database gateway other than :default, e.g.
        #   :cache for a separate cache database: the migration then goes into
        #   config/db/<gateway>_migrate, where `hanami db migrate` looks for that gateway's
        #   migrations
        # @return [String] the migration's path
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table: Store::DEFAULT_TABLE, gateway: nil, now: Time.now.utc)
          dir = File.join(root.to_s, "config", "db", migrations_dir(gateway))
          existing = Dir.glob(File.join(dir, "*_#{NAME}.rb")).min
          if existing
            out.puts "Migration already exists: #{existing}"
            return existing
          end

          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{now.strftime("%Y%m%d%H%M%S")}_#{NAME}.rb")
          File.write(path, render(table: table))
          out.puts "Created #{path}"
          out.puts "Run `hanami db migrate` to create the table."
          path
        end

        # @api private
        # @since 0.1.0
        def migrations_dir(gateway)
          gateway.nil? || gateway.to_s == "default" ? "migrate" : "#{gateway}_migrate"
        end

        # Applies the migration directly to a Sequel database. For tests and non-Hanami use.
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table: Store::DEFAULT_TABLE)
          Sequel.extension :migration
          source = render(table: table, migration_dsl: "Sequel")
          eval(source, TOPLEVEL_BINDING, TEMPLATE).apply(db, direction) # rubocop:disable Security/Eval
        end
      end
    end
  end
end
