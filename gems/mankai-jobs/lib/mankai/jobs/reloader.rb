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
        @cond = ConditionVariable.new
        @reloading = false
        @generation = 0
        @restart_files = scan_restart_files
        @watched = scan_watched(@restart_files)
      end

      # @api private
      # @since 0.1.0
      def changed?
        restart = scan_restart_files
        watched = scan_watched(restart)
        @mutex.synchronize do
          restart != @restart_files || watched != @watched
        end
      end

      # Reloads if anything changed. Returns true if it reloaded.
      #
      # @api private
      # @since 0.1.0
      def call
        loop do
          generation = @mutex.synchronize { @generation }
          restart = scan_restart_files
          current = scan_watched(restart)
          status, restart_changed = claim_reload(generation, restart, current)
          next if status == :retry

          if status == :unchanged
            Logging.warn(@logger, "restart required", files: restart_changed.join(",")) if restart_changed
            return false
          end

          return perform_reload(current, restart_changed)
        end
      end

      private

      # @api private
      # @since 0.3.0
      def claim_reload(generation, restart, current)
        @mutex.synchronize do
          if @reloading
            @cond.wait(@mutex) while @reloading
            return [:retry, nil]
          end
          return [:retry, nil] if @generation != generation

          restart_changed = restart == @restart_files ? nil : diff_paths(@restart_files, restart)
          if restart_changed
            @restart_files = restart
            @generation += 1
          end
          return [:unchanged, restart_changed] if current == @watched

          @reloading = true
          [:reload, restart_changed]
        end
      end

      # @api private
      # @since 0.3.0
      def perform_reload(current, restart_changed)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        reloaded = false
        begin
          Logging.warn(@logger, "restart required", files: restart_changed.join(",")) if restart_changed
          @app.reload
          reloaded = true
        ensure
          @mutex.synchronize do
            if reloaded
              @watched = current
              @generation += 1
            end
            @reloading = false
            @cond.broadcast
          end
        end
        elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
        Logging.info(@logger, "reloaded code", duration_ms: elapsed_ms)
        true
      end

      # @api private
      # @since 0.2.0
      def normalize_watch_dirs(watch_dirs)
        dirs = Array(watch_dirs).map(&:to_s).reject(&:empty?)
        (dirs.empty? ? WATCHED : dirs).freeze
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
        pattern = File.join("**", "*.{#{EXTENSIONS.join(",")}}")
        @watch_dirs.each do |dir|
          base = File.absolute_path?(dir) ? dir : File.join(@root, dir)
          glob_paths(pattern, base: base).each do |rel|
            path = File.join(base, rel)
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
          glob_paths(relative, base: @root).each do |rel|
            path = File.join(@root, rel)
            next unless safe_file?(path)

            mtime = safe_mtime(path)
            mtimes[path] = mtime if mtime
          end
        end
        mtimes
      end

      # @api private
      # @since 0.3.0
      def glob_paths(pattern, base:)
        return [] unless Dir.exist?(base)

        Dir.glob(pattern, base: base)
      rescue Errno::ENOENT, Errno::EACCES, Errno::ELOOP, Errno::ENOTDIR
        []
      end

      # @api private
      # @since 0.3.0
      def safe_file?(path)
        File.file?(path)
      rescue Errno::ENOENT, Errno::EACCES, Errno::ELOOP, Errno::ENOTDIR
        false
      end

      # @api private
      # @since 0.2.0
      def safe_mtime(path)
        File.mtime(path).to_f
      rescue Errno::ENOENT, Errno::EACCES, Errno::ELOOP, Errno::ENOTDIR
        nil
      end
    end
  end
end
