# frozen_string_literal: true

require "erb"
require "fileutils"

module Mankai
  module Jobs
    module SQL
      # Renders mankai-jobs-sql's migrations, and installs them into an app.
      #
      # Migrations are versioned: a newer release adds a migration rather than changing an old
      # one, and `hanami jobs install` writes the ones an app does not have yet.
      #
      # @api public
      # @since 0.1.0
      module Migration
        # @api private
        # @since 0.1.0
        Step = Data.define(:name, :template)

        # @api private
        # @since 0.1.0
        STEPS = [
          Step.new("create_mankai_jobs_tables", "create_jobs_tables.rb.erb"),
          Step.new("add_mankai_jobs_controls", "add_jobs_controls.rb.erb")
        ].freeze

        module_function

        # @param migration_dsl ["ROM::SQL", "Sequel"] the object whose .migration builds it.
        #   Hanami apps use ROM::SQL; plain Sequel projects use Sequel.
        # @param step [Step] which migration (the first by default)
        #
        # @api public
        # @since 0.1.0
        def render(table_prefix: "jobs_", migration_dsl: "ROM::SQL", step: STEPS.first)
          t = Tables.new(table_prefix)
          ERB.new(File.read(template_path(step)), trim_mode: "-").result(binding)
        end

        # Writes the migrations the app does not have yet into config/db/migrate.
        #
        # @return [Array<String>] paths of all the migrations, existing or new
        #
        # @api public
        # @since 0.1.0
        def install(root:, out: $stdout, table_prefix: "jobs_", now: Time.now.utc)
          dir = File.join(root.to_s, "config", "db", "migrate")
          created = []
          paths = STEPS.each_with_index.map do |step, index|
            existing(dir, step, out) || write_step(dir, step, now + index, table_prefix).tap { |path| created << path }
          end

          if created.empty?
            out.puts "Migrations already exist: #{paths.join(", ")}"
          else
            created.each { |path| out.puts "Created #{path}" }
            out.puts "Run `hanami db migrate` to update the tables."
          end
          paths
        end

        # @return [String, nil] the app's copy of a migration, noting duplicate copies
        #
        # @api public
        # @since 0.1.0
        def existing(dir, step, out)
          copies = Dir.glob(File.join(dir, "*_#{step.name}.rb")).sort
          if copies.size > 1
            out.puts "Note: #{step.name} exists #{copies.size} times (#{copies.join(", ")}). " \
              "It is idempotent, so this is harmless, but you can delete all but the first."
          end
          copies.first
        end

        # @api public
        # @since 0.1.0
        def write_step(dir, step, time, table_prefix)
          FileUtils.mkdir_p(dir)
          path = File.join(dir, "#{time.strftime("%Y%m%d%H%M%S")}_#{step.name}.rb")
          File.write(path, render(table_prefix: table_prefix, step: step))
          path
        end

        # Applies the migrations directly to a Sequel database. For tests and non-Hanami use.
        #
        # @api public
        # @since 0.1.0
        def apply(db, direction = :up, table_prefix: "jobs_")
          Sequel.extension :migration
          steps = direction == :up ? STEPS : STEPS.reverse
          steps.each do |step|
            source = render(table_prefix: table_prefix, migration_dsl: "Sequel", step: step)
            migration = eval(source, TOPLEVEL_BINDING, template_path(step)) # rubocop:disable Security/Eval
            migration.apply(db, direction)
          end
        end

        # @api public
        # @since 0.1.0
        def template_path(step)
          File.join(__dir__, "templates", step.template)
        end
      end
    end
  end
end
