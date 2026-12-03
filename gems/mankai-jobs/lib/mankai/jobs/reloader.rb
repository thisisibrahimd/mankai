# frozen_string_literal: true

module Mankai
  module Jobs
    # Reloads a Hanami app's code inside a worker when files change, using Hanami.app.reload
    # (Hanami 3.1+). Workers check between jobs, and reload only while no job is running.
    #
    # `hanami jobs start` sets this up when the app has `config.code_reloading` on (the default in
    # development). Elsewhere: Reloader.for(Hanami.app) returns nil when reloading is unavailable.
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

      # @api private
      # @since 0.1.0
      def self.for(app, logger: nil)
        return unless app.respond_to?(:reload) && app.config.respond_to?(:code_reloading) && app.config.code_reloading

        new(app: app, root: app.root, logger: logger)
      end

      # @api private
      # @since 0.1.0
      def initialize(app:, root:, logger: nil)
        @app = app
        @root = root.to_s
        @logger = logger
        @mutex = Mutex.new
        @signature = signature
      end

      # @api private
      # @since 0.1.0
      def changed?
        @mutex.synchronize { signature != @signature }
      end

      # Reloads if anything changed. Returns true if it reloaded.
      #
      # @api private
      # @since 0.1.0
      def call
        @mutex.synchronize do
          current = signature
          return false if current == @signature

          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          @app.reload
          @signature = current
          elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
          @logger&.info("[mankai-jobs] reloaded code in #{elapsed_ms}ms")
          true
        end
      end

      private

      # @api private
      # @since 0.1.0
      def signature
        pattern = File.join(@root, "{#{WATCHED.join(",")}}", "**", "*.{#{EXTENSIONS.join(",")}}")
        Dir.glob(pattern).sort.map { |path| [path, File.mtime(path).to_f] }.hash
      end
    end
  end
end
