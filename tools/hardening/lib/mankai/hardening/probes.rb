# frozen_string_literal: true

module Mankai
  module Hardening
    # Deterministic runtime probes for thread leaks, IO/FD leaks, trap-context safety,
    # lock-free IO/callback boundaries, and timezone isolation.
    module Probes
      # Runs the block and asserts that no threads spawned inside remain alive afterward.
      # Waits up to `grace` seconds for threads that are actively exiting.
      def self.assert_no_leaked_threads(grace: 2.0)
        before = Thread.list.to_set
        failed = false
        begin
          yield
        rescue Exception # rubocop:disable Lint/RescueException
          failed = true
          raise
        ensure
          leaked = wait_for_exiting_threads(before, grace)
          raise_leaked_threads!(leaked) if !failed && !leaked.empty?
        end
      end

      # Runs the block and asserts that every IO object opened inside (such as IO.pipe ends)
      # is closed by the time the block returns.
      def self.assert_no_leaked_ios
        before = open_ios
        failed = false
        begin
          yield
        rescue Exception # rubocop:disable Lint/RescueException
          failed = true
          raise
        ensure
          leaked = open_ios - before
          unless leaked.empty?
            details = leaked.map { |io| "#{io.class}(fileno=#{safe_fileno(io)}, inspect=#{io.inspect})" }
            leaked.each { |io| safely_close_io(io) }
            raise "Leaked #{leaked.size} open IO handle(s):\n#{details.join("\n")}" unless failed
          end
        end
      end

      # Executes `block` inside an actual OS signal trap (`USR1`) and verifies it completes
      # without raising `ThreadError` ("can't be called from trap context") or any other error.
      def self.assert_trap_safe(timeout: 2.0, &block)
        reader, writer = IO.pipe
        result = {error: nil}
        previous = install_usr1_trap(writer, result, &block)

        Process.kill("USR1", Process.pid)
        verify_trap_outcome!(reader, result, timeout)
      ensure
        Signal.trap("USR1", previous) if previous
        safely_close_io(reader)
        safely_close_io(writer)
      end

      # Asserts that `lock` (Mutex or Monitor) is NOT held by the current thread. Call from
      # inside injected callbacks, database adapters, loggers, or IO spies to prove locks are
      # never held across external I/O or user callbacks.
      def self.assert_unlocked(lock, label: "lock")
        held =
          if lock.respond_to?(:owned?)
            lock.owned?
          elsif lock.respond_to?(:mon_owned?)
            lock.mon_owned?
          else
            raise ArgumentError, "Unsupported lock type: #{lock.class}"
          end

        raise "#{label} must NOT be held across IO/callback boundary" if held
      end

      # Temporarily switches `ENV["TZ"]` and Sequel timezone settings, restoring both in `ensure`.
      def self.with_timezone(tz, database_timezone: nil, application_timezone: nil)
        old_tz = ENV.fetch("TZ", nil)
        old_sequel = snapshot_sequel_timezones

        ENV["TZ"] = tz
        apply_sequel_timezones(database_timezone, application_timezone)
        yield
      ensure
        restore_env_tz(old_tz)
        restore_sequel_timezones(old_sequel)
      end

      def self.wait_for_exiting_threads(before, grace)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + grace
        loop do
          leaked = Thread.list.select { |thread| !before.include?(thread) && thread.alive? }
          return leaked if leaked.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          leaked.each { |thread| thread.join(0.05) }
        end
      end
      private_class_method :wait_for_exiting_threads

      def self.raise_leaked_threads!(leaked)
        details = leaked.map { |t| "#{t.inspect} (#{t.status}): #{t.backtrace&.first(3)&.join(" <- ")}" }
        raise "Leaked #{leaked.size} live thread(s):\n#{details.join("\n")}"
      end
      private_class_method :raise_leaked_threads!

      def self.install_usr1_trap(writer, result, &block)
        Signal.trap("USR1") do
          block.call
          writer.write_nonblock("ok")
        rescue Exception => exception # rubocop:disable Lint/RescueException
          result[:error] = exception
          write_trap_error(writer)
        end
      end
      private_class_method :install_usr1_trap

      def self.write_trap_error(writer)
        writer.write_nonblock("er")
      rescue StandardError
        nil
      end
      private_class_method :write_trap_error

      def self.verify_trap_outcome!(reader, result, timeout)
        raise "Trap handler did not complete within #{timeout}s" unless reader.wait_readable(timeout)

        status = reader.read_nonblock(2)
        raise result[:error] if result[:error]
        raise "Unexpected trap status: #{status.inspect}" unless status == "ok"
      end
      private_class_method :verify_trap_outcome!

      def self.snapshot_sequel_timezones
        return unless defined?(Sequel)

        [Sequel.database_timezone, Sequel.application_timezone]
      end
      private_class_method :snapshot_sequel_timezones

      def self.apply_sequel_timezones(database_timezone, application_timezone)
        return unless defined?(Sequel)

        Sequel.database_timezone = database_timezone unless database_timezone == :keep
        Sequel.application_timezone = application_timezone unless application_timezone == :keep
      end
      private_class_method :apply_sequel_timezones

      def self.restore_sequel_timezones(snapshot)
        return unless snapshot

        Sequel.database_timezone, Sequel.application_timezone = snapshot
      end
      private_class_method :restore_sequel_timezones

      def self.restore_env_tz(old_tz)
        old_tz.nil? ? ENV.delete("TZ") : ENV["TZ"] = old_tz
      end
      private_class_method :restore_env_tz

      def self.open_ios
        ios = Set.new
        ObjectSpace.each_object(IO) do |io|
          next if io.closed?
          next unless safe_fileno(io)

          ios << io
        rescue IOError
          nil
        end
        ios
      end
      private_class_method :open_ios

      def self.safe_fileno(io)
        io.fileno
      rescue IOError
        nil
      end
      private_class_method :safe_fileno

      def self.safely_close_io(io)
        io.close if io && !io.closed?
      rescue IOError
        nil
      end
      private_class_method :safely_close_io
    end
  end
end
