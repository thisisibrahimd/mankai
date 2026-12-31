# frozen_string_literal: true

module Mankai
  module Jobs
    # Reloads a Hanami app's code inside a worker when files change, using Hanami.app.reload
    # (Hanami 3.1+). Workers check between jobs, and reload only while no job is running.
    #
    # `hanami jobs start` sets this up when the app has `config.reloading.enabled` on (the default
    # in development). Elsewhere: Reloader.for(Hanami.app) returns nil when reloading is unavailable.
    #
    # @api private
    # @since 0.1.0
    class Reloader
      # @api private
      # @since 0.1.0
      WATCHED = %w[app config lib slices].freeze
      # @api private
      # @since 0.1.0
      EXTENSIONS = %w[rb yml yaml].freeze
      # Files whose changes cannot be applied in-place by Hanami.app.reload and require a restart.
      #
      # @api private
      # @since 0.2.0
      RESTART_REQUIRED = %w[
        config/app.rb
        config/settings.rb
        config/settings/*.yml
        Gemfile
        Gemfile.lock
        .env
        .env.*
      ].freeze

      # @api private
      # @since 0.1.0
      def self.for(app, logger: nil)
        return unless app.respond_to?(:reload) && app.respond_to?(:config)

        reloading = app.config.respond_to?(:reloading) ? app.config.reloading : nil
        return unless reloading.respond_to?(:enabled) && reloading.enabled

        watch_dirs = reloading.respond_to?(:watch_dirs) ? reloading.watch_dirs : nil
        new(app: app, root: app.root, logger: logger, watch_dirs: watch_dirs)
      end

      # @api private
      # @since 0.1.0
      def initialize(app:, root:, logger: nil, watch_dirs: nil)
        @app = app
        @root = root.to_s
        @logger = logger
        @watch_dirs = normalize_watch_dirs(watch_dirs)
        @mutex = Mutex.new
        @restart_files = scan_restart_files
        @watched = scan_watched(@restart_files)
      end

      # @api private
      # @since 0.1.0
      def changed?
        @mutex.synchronize do
          restart = scan_restart_files
          restart != @restart_files || scan_watched(restart) != @watched
        end
      end

      # Reloads if anything changed. Returns true if it reloaded.
      #
      # @api private
      # @since 0.1.0
      def call
        @mutex.synchronize do
          warn_on_restart_changes
          current = scan_watched(@restart_files)
          return false if current == @watched

          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @app.reload
          @watched = current
          elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
          Logging.info(@logger, "reloaded code", duration_ms: elapsed_ms)
          true
        end
      end

      private

      # @api private
      # @since 0.2.0
      def normalize_watch_dirs(watch_dirs)
        dirs = Array(watch_dirs).map(&:to_s).reject(&:empty?)
        (dirs.empty? ? WATCHED : dirs).freeze
      end

      # @api private
      # @since 0.2.0
      def warn_on_restart_changes
        current = scan_restart_files
        return if current == @restart_files

        changed = diff_paths(@restart_files, current)
        @restart_files = current
        Logging.warn(@logger, "restart required", files: changed.join(","))
      end

      # @api private
      # @since 0.2.0
      def diff_paths(previous, current)
        (previous.keys | current.keys)
          .reject { |path| previous[path] == current[path] }
          .sort
          .map { |path| relative_path(path) }
      end

      # @api private
      # @since 0.2.0
      def relative_path(path)
        prefix = "#{@root}/"
        path.start_with?(prefix) ? path.delete_prefix(prefix) : path
      end

      # @api private
      # @since 0.2.0
      def scan_watched(restart_files)
        mtimes = {}
        @watch_dirs.each do |dir|
          base = File.absolute_path?(dir) ? dir : File.join(@root, dir)
          pattern = File.join(base, "**", "*.{#{EXTENSIONS.join(",")}}")
          Dir.glob(pattern).each do |path|
            next if restart_files.key?(path)

            mtime = safe_mtime(path)
            mtimes[path] = mtime if mtime
          end
        end
        mtimes
      end

      # @api private
      # @since 0.2.0
      def scan_restart_files
        mtimes = {}
        RESTART_REQUIRED.each do |relative|
          Dir.glob(File.join(@root, relative)).each do |path|
            next unless File.file?(path)

            mtime = safe_mtime(path)
            mtimes[path] = mtime if mtime
          end
        end
        mtimes
      end

      # @api private
      # @since 0.2.0
      def safe_mtime(path)
        File.mtime(path).to_f
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
