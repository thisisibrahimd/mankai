# frozen_string_literal: true

module Mankai
  module Workflows
    module Engine
      # Thread-scoped `TracePoint` guard that detects non-deterministic calls made directly by
      # workflow code (clock reads, randomness, threads, file/network IO, `ENV` access) without
      # monkey-patching any Ruby core classes.
      #
      # Library paths (the workflow engine, stdlib `logger`, `dry-monitor`, `dry-logger`,
      # `zeitwerk`, etc.) are allow-listed so internal library calls (such as a logger reading
      # `Time.now`) do not trigger false positives.
      #
      # @api private
      # @since 0.1.0
      class CallGuard
        # Root of `mankai-workflows`'s own `lib/` directory, always allow-listed.
        #
        # @api private
        # @since 0.1.0
        ENGINE_LIB_ROOT = File.expand_path("../../..", __dir__).freeze

        # Path fragments belonging to allow-listed runtime libraries.
        #
        # @api private
        # @since 0.1.0
        ALLOWLISTED_PATH_FRAGMENTS = [
          "/logger/",
          "/logger.rb",
          "/dry/logger",
          "/dry/monitor",
          "/dry/events",
          "/dry/schema",
          "/dry/system",
          "/dry/configurable",
          "/zeitwerk",
          "/lib/mankai/id/",
          "/lib/mankai/jobs/",
          "/lib/mankai/workflows/",
          "/json/",
          "/monitor.rb",
          "<internal:"
        ].freeze

        # Forbidden `ClassName#method` / `ClassName.method` pairs mapped to actionable suggestions.
        #
        # @api private
        # @since 0.1.0
        FORBIDDEN_CALLS = {
          "Time.now" => "use `now` instead",
          "Time.new" => "use `now` or explicit `Time.utc(year, month, day, ...)` instead",
          "Date.today" => "use `now.to_date` instead",
          "DateTime.now" => "use `now` instead",
          "Process.clock_gettime" => "use `now` instead",
          "Kernel#rand" => "use `random.rand` instead",
          "Kernel.rand" => "use `random.rand` instead",
          "Kernel#srand" => "use `random` instead",
          "Kernel.srand" => "use `random` instead",
          "Random.rand" => "use `random.rand` instead",
          "Random.bytes" => "use `random.bytes` instead",
          "Random.urandom" => "use `random.bytes` instead",
          "Random.new_seed" => "use `random` instead",
          "SecureRandom.uuid" => "use `uuid` instead",
          "SecureRandom.hex" => "use `random.hex` instead",
          "SecureRandom.bytes" => "use `random.bytes` instead",
          "SecureRandom.alphanumeric" => "use `random` instead",
          "SecureRandom.random_number" => "use `random.rand` instead",
          "Kernel#sleep" => "use the durable `sleep(seconds)` helper instead",
          "Kernel.sleep" => "use the durable `sleep(seconds)` helper instead",
          "Thread.new" => "threads are not allowed in workflow code; schedule activities instead",
          "Thread.start" => "threads are not allowed in workflow code; schedule activities instead",
          "Thread.fork" => "threads are not allowed in workflow code; schedule activities instead",
          "Process.spawn" => "move subprocesses into an activity",
          "Process.fork" => "move subprocesses into an activity",
          "Kernel#system" => "move subprocesses into an activity",
          "Kernel.system" => "move subprocesses into an activity",
          "Kernel#exec" => "move subprocesses into an activity",
          "Kernel#`" => "move subprocesses into an activity",
          "IO.popen" => "move subprocesses into an activity",
          "IO.read" => "move file IO into an activity",
          "IO.write" => "move file IO into an activity",
          "IO.open" => "move file IO into an activity",
          "File.open" => "move file IO into an activity",
          "File.read" => "move file IO into an activity",
          "File.write" => "move file IO into an activity",
          "File.readlines" => "move file IO into an activity",
          "File.binread" => "move file IO into an activity",
          "File.binwrite" => "move file IO into an activity",
          "File.delete" => "move file IO into an activity",
          "File.exist?" => "move filesystem checks into an activity",
          "Dir.glob" => "move filesystem access into an activity",
          "Dir.entries" => "move filesystem access into an activity",
          "TCPSocket.open" => "move network IO into an activity",
          "TCPSocket.new" => "move network IO into an activity",
          "UDPSocket.new" => "move network IO into an activity",
          "Socket.tcp" => "move network IO into an activity",
          "Net::HTTP.get" => "move HTTP calls into an activity",
          "Net::HTTP.start" => "move HTTP calls into an activity",
          "Net::HTTP.new" => "move HTTP calls into an activity",
          "ENV.[]" => "read ENV outside the workflow or pass values as workflow input",
          "ENV.fetch" => "read ENV outside the workflow or pass values as workflow input",
          "ENV.key?" => "read ENV outside the workflow or pass values as workflow input",
          "ENV.to_h" => "read ENV outside the workflow or pass values as workflow input",
          "ENV.each" => "read ENV outside the workflow or pass values as workflow input"
        }.freeze

        # @param workflow_name [String]
        # @param allowlist [Array<String>] additional allow-listed path prefixes
        #
        # @api private
        # @since 0.1.0
        def initialize(workflow_name:, allowlist: [], logger: nil)
          @workflow_name = workflow_name
          @allowlist = [ENGINE_LIB_ROOT, *allowlist].freeze
          @logger = logger
          @paused = false
          @trace = build_tracepoint
        end

        # Enables the guard on `Thread.current` for the duration of the block, always disabling it
        # in `ensure`. Degrades with a structured warning on runtimes lacking `target_thread:`.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def guard
          enabled = enable_tracepoint
          yield
        ensure
          @trace.disable if enabled
        end

        # @api private
        # @since 0.1.0
        def enable_tracepoint
          @trace.enable(target_thread: Thread.current)
          true
        rescue ArgumentError, NotImplementedError => exception
          Logging.warn(@logger, "TracePoint target_thread unsupported on this Ruby runtime; skipping call guard",
            workflow: @workflow_name, error: exception.message)
          false
        end

        # Temporarily suspends guarding (used while running a `side_effect` block on first run).
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def pause
          previous = @paused
          @paused = true
          yield
        ensure
          @paused = previous
        end

        private

        # @api private
        # @since 0.1.0
        def build_tracepoint
          TracePoint.new(:c_call, :call) do |tp|
            next if @paused

            check_tracepoint(tp)
          end
        end

        # @api private
        # @since 0.1.0
        def check_tracepoint(tp)
          call_name = resolve_call_name(tp)
          return unless call_name

          suggestion = FORBIDDEN_CALLS[call_name]
          return unless suggestion

          site_path, site_line = call_site(tp)
          return if allowlisted_path?(site_path)

          raise IllegalCallError,
            "Illegal call `#{call_name}` in workflow #{@workflow_name} at #{site_path}:#{site_line} — #{suggestion}"
        end

        # @api private
        # @since 0.1.0
        def resolve_call_name(tp)
          method_id = tp.method_id
          return nil unless method_id

          receiver = tp.self
          return "ENV.#{method_id}" if ENV.equal?(receiver)

          case receiver
          when Module
            owner = receiver.name
            owner ? "#{owner}.#{method_id}" : nil
          else
            owner = tp.defined_class&.name
            owner ? "#{owner}##{method_id}" : nil
          end
        end

        # @api private
        # @since 0.1.0
        def call_site(tp)
          return [tp.path.to_s, tp.lineno] if tp.event == :c_call

          callee_path = tp.path.to_s
          loc = caller_locations(1, 10).find do |frame|
            path = (frame.absolute_path || frame.path).to_s
            path != __FILE__ && path != callee_path
          end
          loc ? [(loc.absolute_path || loc.path).to_s, loc.lineno] : [callee_path, tp.lineno]
        end

        # @api private
        # @since 0.1.0
        def allowlisted_path?(path)
          return true if path.empty?
          return true if @allowlist.any? { |prefix| path.start_with?(prefix) }

          ALLOWLISTED_PATH_FRAGMENTS.any? { |fragment| path.include?(fragment) }
        end
      end
    end
  end
end
