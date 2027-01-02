# frozen_string_literal: true

module Mankai
  module Jobs
    # `hanami jobs ...` commands. Loaded only when the gem is required by the hanami CLI inside an
    # app, i.e. when it is in the Gemfile's :cli group:
    #
    #   gem "mankai-jobs", group: [:default, :cli]
    #   gem "mankai-jobs-sql", group: [:default, :cli]
    #
    # @api private
    # @since 0.1.0
    module CLI
      # Thread-safe registry of backend CLI installers registered by adapter gems at load time.
      #
      # @api private
      # @since 0.2.0
      class InstallerRegistry
        # @api private
        # @since 0.2.0
        NOT_FOUND = Object.new.freeze
        private_constant :NOT_FOUND

        # @api private
        # @since 0.2.0
        def initialize
          @mutex = Mutex.new
          @entries = {}
        end

        # @api private
        # @since 0.2.0
        def [](key)
          @mutex.synchronize { @entries[key] }
        end

        # @api private
        # @since 0.2.0
        def []=(key, installer)
          @mutex.synchronize { @entries[key] = installer }
        end

        # @api private
        # @since 0.2.0
        def fetch(key, default = NOT_FOUND)
          value = @mutex.synchronize { @entries.fetch(key, NOT_FOUND) }
          return value unless NOT_FOUND.equal?(value)
          return yield(key) if block_given?
          return default unless NOT_FOUND.equal?(default)

          raise KeyError.new("key not found: #{key.inspect}", receiver: self, key: key)
        end

        # @api private
        # @since 0.2.0
        def keys
          @mutex.synchronize { @entries.keys }
        end

        # @api private
        # @since 0.2.0
        def delete(key)
          @mutex.synchronize { @entries.delete(key) }
        end
      end

      # @api private
      # @since 0.2.0
      INSTALLERS = InstallerRegistry.new
      private_constant :INSTALLERS

      # Installers for `hanami jobs install --backend=NAME`, added by adapter gems:
      # objects with `call(root:, out:, **options)`.
      #
      # @api private
      # @since 0.1.0
      def self.installers
        INSTALLERS
      end

      # Raises UnsupportedError unless the backend defines an optional method a command needs.
      #
      # @api private
      # @since 0.1.0
      def self.supported!(backend, method, missing)
        return backend if backend.respond_to?(method)

        raise UnsupportedError, "#{backend.class} #{missing}"
      end

      # Hanami CLI 3.0 gives commands `out`; 3.1 (dry-cli 2) gives `stdout`.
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
      end

      # @api private
      # @since 0.1.0
      module ProviderOption
        # @api private
        # @since 0.1.0
        def self.included(base)
          base.option :provider, default: "queue", desc: "Name of the provider that registers mankai-jobs"
        end
      end

      # @api private
      # @since 0.1.0
      class Start < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Run job processes (workers, dispatchers, scheduler) until stopped"

        option :mode, default: "fork", values: %w[fork async],
          desc: "Run processes as forks or as threads in one process"
        option :only, desc: "Comma-separated process kinds to run (worker,dispatcher,scheduler)"
        option :prepare, type: :flag, default: false,
          desc: "Prepare the app (lazy loading) instead of booting it. Boots less, but forks share less memory"

        # @api private
        # @since 0.1.0
        def call(provider:, mode:, only: nil, prepare: false, **) # rubocop:disable Metrics/AbcSize, Metrics/PerceivedComplexity
          kinds = only&.split(",")&.map { |kind| kind.strip.to_sym }
          if prepare
            require "hanami/prepare"
            Hanami.app.start(provider.to_sym)
          else
            require "hanami/boot"
          end
          backend = CLI.supported!(
            Hanami.app["#{provider}.backend"], :run, "has no worker processes; jobs run inside this process"
          )
          options = {mode: mode.to_sym, only: kinds}
          # Reload changed code between jobs where Hanami supports it (3.1+, config.reloading.enabled).
          reloader = Reloader.for(Hanami.app, logger: (Hanami.app["logger"] if Hanami.app.key?("logger")))
          options[:reloader] = reloader if reloader && backend.method(:run).parameters.any? { |_, name|
            name == :reloader
          }
          backend.run(**options)
        end
      end

      # @api private
      # @since 0.1.0
      class Install < Hanami::CLI::Commands::App::Command
        include Output

        desc "Install backend files (e.g. database migrations)"

        option :backend, default: "sql", desc: "Backend to install"
        option :table_prefix, desc: "Table name prefix (SQL backend)"

        # @api private
        # @since 0.1.0
        def call(backend:, table_prefix: nil, **)
          installer = CLI.installers.fetch(backend.to_sym) do
            output.puts "Backend #{backend} needs no installation (installers: #{CLI.installers.keys.join(", ")})"
            return
          end

          installer.call(root: app.root, out: output, **{table_prefix: table_prefix}.compact)
        end
      end

      # @api private
      # @since 0.1.0
      class Clear < Hanami::CLI::Commands::App::Command
        include ProviderOption
        include Output

        desc "Delete finished jobs older than the given age"

        option :older_than, default: "86400", desc: "Age in seconds"
        option :queue, desc: "Only this queue"

        # @api private
        # @since 0.1.0
        def call(provider:, older_than:, queue: nil, **)
          require "hanami/prepare"
          Hanami.app.start(provider.to_sym)
          options = {older_than: Time.now.utc - Integer(older_than)}
          options[:queue] = queue if queue
          backend = CLI.supported!(Hanami.app["#{provider}.backend"], :clear_finished, "does not keep finished jobs")
          count = backend.clear_finished(**options)
          output.puts "Deleted #{count} finished jobs#{" from #{queue}" if queue}"
        end
      end
    end
  end
end

Hanami::CLI.register "jobs" do |prefix|
  prefix.register "start", Mankai::Jobs::CLI::Start
  prefix.register "install", Mankai::Jobs::CLI::Install
  prefix.register "clear", Mankai::Jobs::CLI::Clear
end
