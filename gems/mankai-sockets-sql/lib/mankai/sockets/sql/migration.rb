# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  module Sockets
    module SQL
      # Renders and installs the messages migration.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        NAME = "create_mankai_sockets_messages"
        # @api private
        # @since 0.1.0
        TEMPLATE = File.join(__dir__, "templates", "create_sockets_messages.rb.erb")

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"]
        # @return [String] the migration source
        #
        # @api public
        # @since 0.1.0
        def render(table: :sockets_messages, migration_dsl: "ROM::SQL")
          validated = Options.validate_table!(table)
          ERB.new(File.read(TEMPLATE), trim_mode: "-").result_with_hash(
            table: validated, migration_dsl: migration_dsl
          )
        end

        # @param gateway [Symbol, String, nil] a Hanami database gateway other than :default
        # @return [String] the migration's path
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table: :sockets_messages, gateway: nil, now: Time.now.utc)
          validated = Options.validate_table!(table)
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
          out.puts "Run your app's database migration task to create the table."
          path
        end

        # @api private
        # @since 0.1.0
        def migrations_dir(gateway)
          gateway.nil? || gateway.to_s == "default" ? "migrate" : "#{gateway}_migrate"
        end

        # Applies the migration to a Sequel database, for tests and non-Hanami use.
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table: :sockets_messages)
          validated = Options.validate_table!(table)
          Sequel.extension :migration
          build_sequel_migration(validated).apply(db, direction)
        end

        # @api private
        # @since 0.1.0
        def build_sequel_migration(table)
          Sequel.migration do
            up do
              create_table?(table) do
                primary_key :id, type: :Bignum
                Bignum :stream_hash, null: false
                String :stream, size: 255, null: false
                String :payload, text: true, null: false
                Time :created_at, null: false

                index [:stream_hash, :id]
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
