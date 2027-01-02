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

        # @api private
        # @since 0.2.0
        ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze
        private_constant :ALLOWED_DSLS

        # @api private
        # @since 0.2.0
        GATEWAY_PATTERN = /\A[a-z_][a-z0-9_]*\z/
        private_constant :GATEWAY_PATTERN

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"]
        # @return [String] the migration source
        # @raise [Mankai::Sockets::ConfigurationError] when `table` or `migration_dsl` is invalid
        #
        # @api public
        # @since 0.1.0
        def render(table: :sockets_messages, migration_dsl: "ROM::SQL")
          dsl = ALLOWED_DSLS.find { |allowed| migration_dsl.instance_of?(String) && allowed == migration_dsl }
          unless dsl
            raise ConfigurationError,
              "invalid migration_dsl #{migration_dsl.inspect}; use #{ALLOWED_DSLS.inspect}"
          end

          validated = Options.validate_table!(table)
          ERB.new(File.read(TEMPLATE), trim_mode: "-").result_with_hash(
            table: validated, migration_dsl: dsl
          )
        end

        # @param gateway [Symbol, String, nil] a Hanami database gateway other than :default
        # @return [String] the migration's path
        # @raise [Mankai::Sockets::ConfigurationError] when `table` or `gateway` is invalid
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table: :sockets_messages, gateway: nil, now: Time.now.utc)
          validated = Options.validate_table!(table)
          dir = File.join(root.to_s, "config", "db", migrations_dir(gateway))
          existing = find_existing(dir)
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
        # @since 0.2.0
        def find_existing(dir)
          return nil unless Dir.exist?(dir)

          match = Dir.glob("*_#{NAME}.rb", base: dir).min
          match && File.join(dir, match)
        end

        # @api private
        # @since 0.1.0
        def migrations_dir(gateway)
          return "migrate" if gateway.nil?

          name = validate_gateway!(gateway)
          name == "default" ? "migrate" : "#{name}_migrate"
        end

        # @api private
        # @since 0.2.0
        def validate_gateway!(gateway)
          unless gateway.is_a?(String) || gateway.is_a?(Symbol)
            raise ConfigurationError,
              "invalid gateway #{gateway.inspect}; use a Symbol or String of lowercase letters, digits and underscores"
          end

          name = gateway.to_s
          unless name.encoding.ascii_compatible? && name.valid_encoding? && name.match?(GATEWAY_PATTERN)
            raise ConfigurationError,
              "invalid gateway #{gateway.inspect}; use lowercase letters, digits and underscores"
          end

          name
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
