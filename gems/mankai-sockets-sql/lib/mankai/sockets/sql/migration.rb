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
          ERB.new(File.read(TEMPLATE), trim_mode: "-").result_with_hash(
            table: table, migration_dsl: migration_dsl
          )
        end

        # @return [String] the migration's path
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table: :sockets_messages, now: Time.now.utc)
          dir = File.join(root.to_s, "config", "db", "migrate")
          existing = Dir.glob(File.join(dir, "*_#{NAME}.rb")).min
          if existing
            out.puts "Migration already exists: #{existing}"
            return existing
          end

          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{now.strftime("%Y%m%d%H%M%S")}_#{NAME}.rb")
          File.write(path, render(table: table))
          out.puts "Created #{path}"
          out.puts "Run your app's database migration task to create the table."
          path
        end

        # Applies the migration to a Sequel database, for tests and non-Hanami use.
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table: :sockets_messages)
          Sequel.extension :migration
          source = render(table: table, migration_dsl: "Sequel")
          eval(source, TOPLEVEL_BINDING, TEMPLATE).apply(db, direction) # rubocop:disable Security/Eval
        end
      end
    end
  end
end
