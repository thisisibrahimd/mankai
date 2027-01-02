# frozen_string_literal: true

require "json"

module Mankai
  module Workflows
    # `hanami workflows ...` commands. Loaded only when the gem is required by the Hanami CLI
    # inside an app (when listed in the Gemfile's `:cli` group).
    #
    # @api private
    # @since 0.1.0
    module CLI
      # Thread-safe registry of store installers registered by adapter gems at load time.
      #
      # @api private
      # @since 0.1.0
      class InstallerRegistry
        # @api private
        # @since 0.1.0
        NOT_FOUND = Object.new.freeze
        private_constant :NOT_FOUND

        # @api private
        # @since 0.1.0
        def initialize
          @mutex = Mutex.new
          @entries = {}
        end

        # @api private
        # @since 0.1.0
        def [](key)
          @mutex.synchronize { @entries[key] }
        end

        # @api private
        # @since 0.1.0
        def []=(key, installer)
          @mutex.synchronize { @entries[key] = installer }
        end

        # @api private
        # @since 0.1.0
        def fetch(key, default = NOT_FOUND)
          value = @mutex.synchronize { @entries.fetch(key, NOT_FOUND) }
          return value unless NOT_FOUND.equal?(value)
          return yield(key) if block_given?
          return default unless NOT_FOUND.equal?(default)

          raise KeyError.new("key not found: #{key.inspect}", receiver: self, key: key)
        end

        # @api private
        # @since 0.1.0
        def keys
          @mutex.synchronize { @entries.keys }
        end

        # @api private
        # @since 0.1.0
        def delete(key)
          @mutex.synchronize { @entries.delete(key) }
        end
      end

      # @api private
      # @since 0.1.0
      INSTALLERS = InstallerRegistry.new
      private_constant :INSTALLERS

      # Installers for `hanami workflows install --backend=NAME`, registered by adapter gems.
      #
      # @api private
      # @since 0.1.0
      def self.installers
        INSTALLERS
      end

      # Parses strict JSON object input for `hanami workflows retry --input`.
      #
      # @param raw [String, nil]
      # @return [Hash, nil]
      # @raise [Mankai::Workflows::ConfigurationError]
      #
      # @api private
      # @since 0.1.0
      def self.parse_json_object!(raw)
        return nil if raw.nil?

        parsed = JSON.parse(raw)
        unless parsed.is_a?(Hash)
          raise ConfigurationError, "--input must be a JSON object (e.g. '{\"user_id\":1}'), got #{parsed.class}"
        end

        parsed
      rescue JSON::ParserError => exception
        raise ConfigurationError, "Invalid JSON for --input: #{exception.message}", cause: exception
      end

      # Helper bridging Hanami CLI 3.0 (`out`) and 3.1 (`stdout`).
      #
      # @api private
      # @since 0.1.0
      module Output
        private

        # @api private
        # @since 0.1.0
        def output
          return out if respond_to?(:out, true)
          return stdout if respond_to?(:stdout, true)

          $stdout
        end

        # @api private
        # @since 0.1.0
        def resolve_client(provider)
          target_app = app if respond_to?(:app, true) && app.respond_to?(:start) && app.respond_to?(:[])
          unless target_app
            require "hanami/prepare" unless defined?(Hanami) && Hanami.respond_to?(:app?) && Hanami.app?
            target_app = Hanami.app
          end
          target_app.start(provider.to_sym)
          target_app[provider.to_s]
        end
      end

      # @api private
      # @since 0.1.0
      module ProviderOption
        # @api private
        # @since 0.1.0
        def self.included(base)
          base.option :provider, default: "workflows", desc: "Name of the provider that registers mankai-workflows"
        end
      end

      # Strictly additive installer writing an editable, idempotent SQL migration and printing
      # setup snippets without modifying `config/`.
      #
      # @api private
      # @since 0.1.0
      class Install < Hanami::CLI::Commands::App::Command
        include Output

        desc "Install workflow store files (e.g. database migration) and print setup instructions"

        option :backend, default: "sql", desc: "Store backend to install"
        option :table_prefix, desc: "Table name prefix (SQL store)"
        option :upgrade, type: :boolean, default: false,
          desc: "Install the additive Phase 2 composition upgrade migration"

        # @api private
        # @since 0.1.0
        def call(backend:, table_prefix: nil, upgrade: false, **)
          installer = CLI.installers.fetch(backend.to_sym) do
            output.puts "Backend #{backend} needs no installation (installers: #{CLI.installers.keys.join(", ")})"
            return
          end

          opts = {table_prefix: table_prefix}.compact
          opts[:upgrade] = true if upgrade
          installer.call(root: app.root, out: output, **opts)
          print_setup_snippets unless upgrade
        end

        private

        # @api private
        # @since 0.1.0
        def print_setup_snippets
          output.puts <<~SNIPPET

            Next steps:
            1. Add workflow library jobs to config/providers/queue.rb:
                 config.library_jobs = config.library_jobs.merge(Mankai::Workflows::LIBRARY_JOBS)

            2. Create config/providers/workflows.rb:
                 require "mankai/workflows"
                 require "mankai/workflows/sql"

                 Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
                   configure do |config|
                     config.workflows = {"onboarding" => "workflows.onboarding"}
                   end
                 end
          SNIPPET
        end
      end

      # @api private
      # @since 0.1.0
      class List < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "List workflow runs (newest first)"

        option :type, desc: "Filter by workflow type"
        option :status, desc: "Filter by status"
        option :limit, default: "50", desc: "Maximum runs to show"
        option :after, desc: "Run id cursor from previous page"

        # @api private
        # @since 0.1.0
        def call(provider: "workflows", type: nil, status: nil, limit: "50", after: nil, **)
          client = resolve_client(provider)
          result = client.list(type: type, status: status, limit: Integer(limit), after: after)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          page = result.value!
          page.items.each do |run|
            output.puts "#{run.workflow_id}\t#{run.run_id}\t#{run.type}\t#{run.status}\t#{run.started_at&.iso8601}"
          end
          output.puts "next_cursor: #{page.next_cursor}" if page.next_cursor
        end
      end

      # @api private
      # @since 0.1.0
      class Show < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Show details of the latest run for a workflow id"

        argument :workflow_id, required: true, desc: "Workflow id"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.describe(workflow_id)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          run = result.value!
          output.puts JSON.pretty_generate(format_run(run))
        end

        private

        # @api private
        # @since 0.1.0
        def format_run(run)
          {
            "workflow_id" => run.workflow_id,
            "run_id" => run.run_id,
            "type" => run.type,
            "status" => run.status,
            "close_reason" => run.close_reason,
            "queue" => run.queue,
            "history_length" => run.history_length,
            "result" => run.result,
            "error" => run.error&.to_h,
            "started_at" => run.started_at&.iso8601,
            "closed_at" => run.closed_at&.iso8601
          }
        end
      end

      # @api private
      # @since 0.1.0
      class History < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Print history events for a workflow run"

        argument :workflow_id, required: true, desc: "Workflow id"
        option :run_id, desc: "Specific run id (defaults to latest)"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id: nil, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.history(workflow_id, run_id: run_id)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          result.value!.each do |evt|
            output.puts "#{evt.seq}\t#{evt.recorded_at&.iso8601}\t#{evt.type}\t#{JSON.generate(evt.data)}"
          end
        end
      end

      # @api private
      # @since 0.1.0
      class Export < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Export a run's history in the JSON replay format"

        argument :workflow_id, required: true, desc: "Workflow id"
        option :run_id, desc: "Specific run id (defaults to latest)"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, run_id: nil, provider: "workflows", **)
          client = resolve_client(provider)
          desc = client.describe(workflow_id)
          return output.puts("Error: #{desc.failure.inspect}") if desc.failure?

          events = client.history(workflow_id, run_id: run_id)
          return output.puts("Error: #{events.failure.inspect}") if events.failure?

          payload = {
            "workflow_id" => desc.value!.workflow_id,
            "run_id" => run_id || desc.value!.run_id,
            "type" => desc.value!.type,
            "events" => events.value!.map(&:to_h)
          }
          output.puts JSON.pretty_generate(payload)
        end
      end

      # @api private
      # @since 0.1.0
      class Cancel < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Request graceful cancellation of an open workflow run"

        argument :workflow_id, required: true, desc: "Workflow id"
        option :reason, desc: "Cancellation reason"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, reason: nil, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.cancel(workflow_id, reason: reason)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          output.puts "Cancellation requested for #{workflow_id} (#{result.value!.run_id})"
        end
      end

      # @api private
      # @since 0.1.0
      class Terminate < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Immediately terminate an open workflow run without running workflow code"

        argument :workflow_id, required: true, desc: "Workflow id"
        option :reason, desc: "Termination reason"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, reason: nil, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.terminate(workflow_id, reason: reason)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          output.puts "Terminated #{workflow_id} (#{result.value!.run_id})"
        end
      end

      # @api private
      # @since 0.1.0
      class Suspend < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Suspend an open workflow run"

        argument :workflow_id, required: true, desc: "Workflow id"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.suspend(workflow_id)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          output.puts "Suspended #{workflow_id} (#{result.value!.run_id})"
        end
      end

      # @api private
      # @since 0.1.0
      class Resume < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Resume a suspended workflow run"

        argument :workflow_id, required: true, desc: "Workflow id"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, provider: "workflows", **)
          client = resolve_client(provider)
          result = client.resume(workflow_id)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          output.puts "Resumed #{workflow_id} (#{result.value!.run_id})"
        end
      end

      # @api private
      # @since 0.1.0
      class Retry < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Start a new run for a closed workflow id"

        argument :workflow_id, required: true, desc: "Workflow id"
        option :input, desc: "Strict JSON object replacing the recorded input"

        # @api private
        # @since 0.1.0
        def call(workflow_id:, input: nil, provider: "workflows", **)
          parsed_input = CLI.parse_json_object!(input)
          client = resolve_client(provider)
          result = parsed_input.nil? ? client.retry(workflow_id) : client.retry(workflow_id, input: parsed_input)
          return output.puts("Error: #{result.failure.inspect}") if result.failure?

          handle = result.value!
          output.puts "Started #{handle.workflow_id} (#{handle.run_id})"
        end
      end
    end
  end
end

Hanami::CLI.register "workflows" do |prefix|
  prefix.register "install", Mankai::Workflows::CLI::Install
  prefix.register "list", Mankai::Workflows::CLI::List
  prefix.register "show", Mankai::Workflows::CLI::Show
  prefix.register "history", Mankai::Workflows::CLI::History
  prefix.register "export", Mankai::Workflows::CLI::Export
  prefix.register "cancel", Mankai::Workflows::CLI::Cancel
  prefix.register "terminate", Mankai::Workflows::CLI::Terminate
  prefix.register "suspend", Mankai::Workflows::CLI::Suspend
  prefix.register "resume", Mankai::Workflows::CLI::Resume
  prefix.register "retry", Mankai::Workflows::CLI::Retry
end
