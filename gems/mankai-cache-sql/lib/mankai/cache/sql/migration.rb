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

        # @api private
        # @since 0.2.0
        ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"] the object whose .migration builds it.
        #   Hanami apps use ROM::SQL; plain Sequel projects use Sequel.
        #
        # @api public
        # @since 0.1.0
        def render(table: Store::DEFAULT_TABLE, migration_dsl: "ROM::SQL")
          unless ALLOWED_DSLS.include?(migration_dsl)
            raise ConfigurationError,
              "invalid migration_dsl #{migration_dsl.inspect}; use #{ALLOWED_DSLS.inspect}"
          end

          validated = Store.validate_table!(table)
          ERB.new(File.read(TEMPLATE), trim_mode: "-").result_with_hash(
            table: validated, migration_dsl: migration_dsl
          )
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
          validated = Store.validate_table!(table)
          dir = File.join(root.to_s, "config", "db", migrations_dir(gateway))
          existing = Dir.glob(File.join(dir, "*_#{NAME}.rb")).min
          if existing
            out.puts "Migration already exists: #{existing}"
            return existing
          end

          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{now.strftime("%Y%m%d%H%M%S")}_#{NAME}.rb")
          File.write(path, render(table: validated))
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
          validated = Store.validate_table!(table)
          Sequel.extension :migration
          build_sequel_migration(validated).apply(db, direction)
        end

        # @api private
        # @since 0.2.0
        def build_sequel_migration(table)
          Sequel.migration do
            up do
              create_table?(table) do
                primary_key :id, type: :Bignum
                Bignum :key_hash, null: false
                File :key, null: false
                File :value, null: false, size: :medium
                Integer :byte_size, null: false
                Time :created_at, null: false

                index :key_hash, unique: true
              end
            end

            down do
              drop_table?(table)
            end
          end
        end
      end
    end
  end
end
