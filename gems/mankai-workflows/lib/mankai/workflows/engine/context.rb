# frozen_string_literal: true

require "digest"
require "dry/monads"

module Mankai
  module Workflows
    module Engine
      # Fiber-local execution context mediating every deterministic API call from workflow code.
      #
      # Stored exclusively in `Fiber[:mankai_workflow_context]` (never on `Workflow` ivars) so
      # Hanami 3 memoized workflow components stay isolated across concurrent worker threads.
      #
      # @api private
      # @since 0.1.0
      class Context
        include Dry::Monads[:result]
        extend Dry::Monads[:result]

        # Fiber-local storage key for the active execution context.
        #
        # @api private
        # @since 0.1.0
        FIBER_KEY = :mankai_workflow_context

        # Internal unwind exception carrying an explicit `fail_workflow` or validation/config fault.
        #
        # @api private
        # @since 0.1.0
        class FaultSignal < Error
          # @api private
          # @since 0.1.0
          attr_reader :problem

          # @api private
          # @since 0.1.0
          attr_reader :close_reason

          # @api private
          # @since 0.1.0
          def initialize(problem, close_reason: "faulted")
            @problem = problem
            @close_reason = close_reason
            super(problem.detail || problem.title || problem.type)
          end
        end

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :workflow_id

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :run_id

        # @return [String]
        #
        # @api private
        # @since 0.1.0
        attr_reader :workflow_type

        # @return [Array<Object>]
        #
        # @api private
        # @since 0.1.0
        def new_commands
          @new_commands.dup.freeze
        end

        # @param command [Object]
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def append_command(command)
          @new_commands << command
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        attr_reader :replaying

        class << self
          # Returns the active {Context} for the current Fiber, or raises {IllegalCallError}.
          #
          # @return [Context]
          # @raise [Mankai::Workflows::IllegalCallError]
          #
          # @api private
          # @since 0.1.0
          def current!
            ctx = Fiber[FIBER_KEY]
            return ctx if ctx

            raise IllegalCallError, "Workflow helpers may only be called while a workflow is executing"
          end

          # Binds `context` to the current Fiber for the duration of the block.
          #
          # @param context [Context]
          # @return [Object]
          #
          # @api private
          # @since 0.1.0
          def with_current(context)
            previous = Fiber[FIBER_KEY]
            Fiber[FIBER_KEY] = context
            yield
          ensure
            Fiber[FIBER_KEY] = previous
          end

          # Serializes an activity business `Failure` value preserving Symbol tags across JSON.
          #
          # @param value [Object]
          # @return [Dry::Monads::Result] Success(encoded_hash) or Failure(Problem)
          #
          # @api private
          # @since 0.1.0
          def encode_failure(value)
            if value.is_a?(Symbol)
              Success({"kind" => "symbol", "value" => value.name})
            elsif value.is_a?(Array) && !value.empty? && value.first.is_a?(Symbol)
              Values.validate_and_normalize(value[1..], label: "failure").fmap do |rest|
                {"kind" => "tagged", "tag" => value.first.name, "rest" => rest}
              end
            else
              Values.validate_and_normalize(value, label: "failure").fmap do |normalized|
                {"kind" => "value", "value" => normalized}
              end
            end
          end

          # Restores an activity business `Failure` value from its encoded JSON representation.
          #
          # @param encoded [Hash]
          # @return [Object]
          #
          # @api private
          # @since 0.1.0
          def decode_failure(encoded)
            case encoded["kind"]
            when "symbol"
              encoded["value"].to_sym
            when "tagged"
              [encoded["tag"].to_sym, *Values.deep_dup(encoded["rest"])]
            else
              Values.deep_dup(encoded["value"])
            end
          end
        end

        # @param run [RunDescription]
        # @param history [Array<HistoryEvent>]
        # @param registry [Registry, nil]
        # @param ids [IDs]
        # @param call_guard [CallGuard, nil]
        # @param read_only [Boolean]
        #
        # @api private
        # @since 0.1.0
        def initialize(run:, history:, registry: nil, ids: IDs.new, call_guard: nil, read_only: false)
          @workflow_id = run.workflow_id
          @run_id = run.run_id
          @workflow_type = run.type
          @registry = registry
          @ids = ids
          @call_guard = call_guard
          @read_only = read_only
          @new_commands = []
          @shielded_depth = 0
          @command_index = 0
          @consumed_signal_seqs = {}

          index_history(history, fallback_time: run.started_at)
          @random = Random.new(Digest::SHA256.digest(@run_id).unpack1("Q>"))
          @replaying = @command_events.any?
        end

        # @return [Boolean]
        #
        # @api private
        # @since 0.1.0
        def waiting?
          @waiting == true
        end

        # @return [Time]
        #
        # @api private
        # @since 0.1.0
        def now
          @current_time
        end

        # @return [Random]
        #
        # @api private
        # @since 0.1.0
        attr_reader :random

        # Generates a deterministic RFC 4122 version-4 UUID from the run's seeded RNG.
        #
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def uuid
          bytes = @random.bytes(16).unpack("C16")
          bytes[6] = (bytes[6] & 0x0f) | 0x40
          bytes[8] = (bytes[8] & 0x3f) | 0x80
          hex = bytes.pack("C16").unpack1("H*")
          "#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-#{hex[16, 4]}-#{hex[20, 12]}"
        end

        # Generates a deterministic lowercase ULID timed by {#now} and seeded by {#random}.
        #
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def ulid
          @ids.deterministic_ulid(time: @current_time, random: @random)
        end

        # Schedules or replays an activity invocation.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def activity(key, input:, queue: nil, retry_policy: nil, timeouts: nil)
          resolved_key, activity_instance = resolve_activity_for_call!(key)
          normalized_input = validate_json!(input, label: "activity #{key} input")

          event = next_command_event
          if event
            replay_activity(event, resolved_key)
          else
            schedule_new_activity(
              key: resolved_key,
              activity_instance: activity_instance,
              input: normalized_input,
              queue: queue,
              retry_policy: retry_policy,
              timeouts: timeouts
            )
          end
        end

        # Schedules or replays a durable timer sleep.
        #
        # @param seconds [Numeric]
        # @return [nil]
        #
        # @api private
        # @since 0.1.0
        def sleep(seconds)
          duration = validate_duration!(seconds, label: "sleep")
          event = next_command_event

          if event
            replay_sleep(event)
          else
            pause_for_read_only!
            deliver_cancel_if_requested!
            emit_command(Commands::ScheduleTimer.new(duration: duration, fire_at: @current_time + duration))
            wait_yield!
          end
        end

        # Waits for a single named signal, optionally with a timeout.
        #
        # @param name [Symbol, String]
        # @param timeout [Numeric, nil]
        # @return [Signal, nil]
        #
        # @api private
        # @since 0.1.0
        def wait_for(name, timeout: nil)
          wait_for_any(name, timeout: timeout)
        end

        # Waits for the first signal matching any of `names`, optionally with a timeout.
        #
        # @param names [Array<Symbol, String>]
        # @param timeout [Numeric, nil]
        # @return [Signal, nil]
        #
        # @api private
        # @since 0.1.0
        def wait_for_any(*names, timeout: nil)
          signal_names = normalize_signal_names!(names)
          timeout_sec = timeout.nil? ? nil : validate_duration!(timeout, label: "wait timeout")

          event = next_command_event
          if event&.type == Events::SIGNAL_CONSUMED
            replay_consumed_signal(event, signal_names)
          elsif event&.type == Events::TIMER_SCHEDULED
            replay_timed_wait(event, signal_names)
          elsif event
            handle_unexpected_wait_event(event, signal_names)
          else
            execute_new_wait(signal_names, timeout_sec)
          end
        end

        # Runs `block` once, recording its JSON-round-tripped result; returns the recorded value
        # on replay without invoking `block`.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def side_effect(&block)
          raise ArgumentError, "side_effect requires a block" unless block

          event = next_command_event
          if event
            assert_event_type!(event, Events::SIDE_EFFECT_RECORDED, actual: "SideEffectRecorded")
            advance_command_cursor!
            return Values.deep_dup(event.data["value"])
          end

          pause_for_read_only!
          raw = @call_guard ? @call_guard.pause(&block) : yield
          normalized = validate_json!(raw, label: "side_effect")
          emit_command(Commands::RecordSideEffect.new(value: normalized))
          Values.deep_dup(normalized)
        end

        # Executes `block` shielded from cancellation delivery.
        #
        # @return [Object]
        #
        # @api private
        # @since 0.1.0
        def shielded
          @shielded_depth += 1
          yield
        ensure
          @shielded_depth -= 1
        end

        # Asserts that workflow execution consumed every recorded command event in history.
        #
        # @raise [Mankai::Workflows::NonDeterminismError]
        # @return [nil]
        #
        # @api private
        # @since 0.1.0
        def assert_replay_complete!
          unconsumed = next_command_event
          return nil unless unconsumed

          raise NonDeterminismError,
            "Non-determinism at seq #{unconsumed.seq}: workflow returned without replaying " \
            "recorded #{unconsumed.type}"
        end

        # Explicitly faults the workflow run with a custom CNCF {Problem}.
        #
        # @return [void]
        #
        # @api private
        # @since 0.1.0
        def fail_workflow(type:, status:, title:, detail:, instance:, details:)
          problem = Problem.new(
            type: type.to_s,
            status: status,
            title: title,
            detail: detail,
            instance: instance,
            details: details
          )
          raise FaultSignal.new(problem, close_reason: "faulted")
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message), close_reason: "faulted")
        end

        private

        # @api private
        # @since 0.1.0
        def index_history(history, fallback_time:)
          @command_events = []
          @activity_outcomes = {}
          @timer_outcomes = {}
          @signals = []
          @signals_by_seq = {}
          @cancel_event = nil
          @current_time = fallback_time || Time.now.utc

          history.each { |event| index_event(event) }
        end

        # @api private
        # @since 0.1.0
        def index_event(event)
          @current_time = event.recorded_at if event.type == Events::WORKFLOW_STARTED && event.recorded_at
          @command_events << event if Events::COMMAND_EVENTS.include?(event.type)
          index_outcome_event(event)
        end

        # @api private
        # @since 0.1.0
        def index_outcome_event(event)
          case event.type
          when Events::ACTIVITY_COMPLETED, Events::ACTIVITY_FAILED, Events::ACTIVITY_CANCELLED
            @activity_outcomes[event.data["scheduled_seq"]] = event
          when Events::TIMER_FIRED, Events::TIMER_CANCELLED
            @timer_outcomes[event.data["scheduled_seq"]] = event
          when Events::SIGNAL_RECEIVED
            @signals << event
            @signals_by_seq[event.seq] = event
          when Events::WORKFLOW_CANCEL_REQUESTED
            @cancel_event ||= event
          end
        end

        # @api private
        # @since 0.1.0
        def next_command_event
          @command_events[@command_index]
        end

        # @api private
        # @since 0.1.0
        def advance_command_cursor!
          @command_index += 1
          @replaying = @command_index < @command_events.length
        end

        # @api private
        # @since 0.1.0
        def advance_time(timestamp)
          return unless timestamp.is_a?(Time)

          utc = timestamp.getutc
          @current_time = utc if utc > @current_time
        end

        # @api private
        # @since 0.1.0
        def emit_command(command)
          @new_commands << command
        end

        # @api private
        # @since 0.1.0
        def wait_yield!
          @waiting = true
          Fiber.yield(:wait)
        end

        # @api private
        # @since 0.1.0
        def pause_for_read_only!
          wait_yield! if @read_only
        end

        # @api private
        # @since 0.1.0
        def shielded?
          @shielded_depth.positive?
        end

        # @api private
        # @since 0.1.0
        def cancel_requested?
          !@cancel_event.nil?
        end

        # @api private
        # @since 0.1.0
        def cancel_reason
          @cancel_event&.data&.dig("reason")
        end

        # @api private
        # @since 0.1.0
        def deliver_cancel_if_requested!
          raise CancelledError, cancel_reason if !shielded? && cancel_requested?
        end

        # @api private
        # @since 0.1.0
        def resolve_activity_for_call!(key)
          return [key.to_s, nil] unless @registry

          resolve = lambda do
            qualified = key.is_a?(String) ? @registry.qualify_activity_key(key) : key
            result = @registry.resolve_activity(key)
            raise FaultSignal.new(result.failure, close_reason: "faulted") if result.failure?

            [qualified, result.value!]
          end

          @call_guard ? @call_guard.pause(&resolve) : resolve.call
        end

        # @api private
        # @since 0.1.0
        def replay_activity(event, resolved_key)
          assert_event_type!(event, Events::ACTIVITY_SCHEDULED, actual: "ActivityScheduled(#{resolved_key})")
          if event.data["key"] != resolved_key
            raise NonDeterminismError,
              "Non-determinism at seq #{event.seq}: expected ActivityScheduled(#{event.data["key"].inspect}), " \
              "got ActivityScheduled(#{resolved_key.inspect})"
          end

          advance_command_cursor!
          outcome = @activity_outcomes[event.seq]
          unless outcome
            if !shielded? && cancel_requested?
              emit_command(Commands::CancelActivity.new(scheduled_seq: event.seq)) unless @read_only
              raise CancelledError, cancel_reason
            end
            wait_yield!
          end

          advance_time(outcome.recorded_at)
          decode_activity_outcome(outcome)
        end

        # @api private
        # @since 0.1.0
        def decode_activity_outcome(outcome)
          case outcome.type
          when Events::ACTIVITY_COMPLETED
            Success(Values.deep_dup(outcome.data["result"]))
          when Events::ACTIVITY_FAILED
            if outcome.data.key?("failure")
              Failure(self.class.decode_failure(outcome.data["failure"]))
            else
              Failure[:activity_failed, Problem.from_h(outcome.data["error"])]
            end
          when Events::ACTIVITY_CANCELLED
            raise CancelledError, cancel_reason
          end
        end

        # @api private
        # @since 0.1.0
        def schedule_new_activity(key:, activity_instance:, input:, queue:, retry_policy:, timeouts:)
          pause_for_read_only!
          deliver_cancel_if_requested!

          validated_input = validate_activity_schema!(key, activity_instance, input)
          effective_queue = resolve_activity_queue(queue, activity_instance)
          effective_policy = resolve_retry_policy(retry_policy, activity_instance)
          effective_timeouts = resolve_timeouts(timeouts, activity_instance)

          emit_command(
            Commands::ScheduleActivity.new(
              key: key,
              input: validated_input,
              queue: effective_queue,
              retry_policy: effective_policy.to_h,
              timeouts: effective_timeouts.to_h,
              shielded: shielded?
            )
          )
          wait_yield!
        end

        # @api private
        # @since 0.1.0
        def validate_activity_schema!(key, activity_instance, input)
          schema = activity_instance&.class&.config&.input_schema
          return input unless schema

          result = schema.call(input)
          if result.failure?
            raise FaultSignal.new(
              Problem.validation(
                detail: "Invalid input for activity #{key.inspect}: #{result.errors.to_h.inspect}",
                details: {"errors" => Values.validate_and_normalize(result.errors.to_h).value_or({})}
              )
            )
          end

          validate_json!(result.to_h, label: "activity #{key} input")
        end

        # @api private
        # @since 0.1.0
        def resolve_activity_queue(queue, activity_instance)
          value = queue || default_activity_queue(activity_instance)
          return value if value.is_a?(String) && !value.empty? && Values.utf8_compatible?(value)

          raise FaultSignal.new(Problem.validation(detail: "Invalid activity queue #{value.inspect}"))
        end

        # @api private
        # @since 0.1.0
        def default_activity_queue(activity_instance)
          return "default" unless activity_instance

          activity_instance.class.config.queue || "default"
        end

        # @api private
        # @since 0.1.0
        def resolve_retry_policy(override, activity_instance)
          raw = override.nil? ? activity_instance&.class&.config&.retry_policy : override
          RetryPolicy.coerce(raw)
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message))
        end

        # @api private
        # @since 0.1.0
        def resolve_timeouts(override, activity_instance)
          raw = override.nil? ? activity_instance&.class&.config&.timeouts : override
          Timeouts.coerce(raw)
        rescue ArgumentError => exception
          raise FaultSignal.new(Problem.validation(detail: exception.message))
        end

        # @api private
        # @since 0.1.0
        def replay_sleep(event)
          assert_event_type!(event, Events::TIMER_SCHEDULED, actual: "TimerScheduled")
          advance_command_cursor!
          outcome = @timer_outcomes[event.seq]

          unless outcome
            if !shielded? && cancel_requested?
              emit_command(Commands::CancelTimer.new(scheduled_seq: event.seq, reason: "cancelled")) unless @read_only
              raise CancelledError, cancel_reason
            end
            wait_yield!
          end

          advance_time(outcome.recorded_at)
          raise CancelledError, cancel_reason if outcome.type == Events::TIMER_CANCELLED

          nil
        end

        # @api private
        # @since 0.1.0
        def replay_consumed_signal(event, signal_names)
          name = event.data["name"].to_sym
          unless signal_names.include?(name)
            raise NonDeterminismError,
              "Non-determinism at seq #{event.seq}: expected SignalConsumed(#{name.inspect}), " \
              "got wait_for(#{signal_names.inspect})"
          end

          advance_command_cursor!
          signal_seq = event.data["signal_seq"]
          @consumed_signal_seqs[signal_seq] = true
          original = @signals.find { |sig_evt| sig_evt.seq == signal_seq }
          advance_time(original ? original.recorded_at : event.recorded_at)
          build_signal_from_consumed(event)
        end

        # @api private
        # @since 0.1.0
        def replay_timed_wait(event, signal_names)
          advance_command_cursor!
          outcome = @timer_outcomes[event.seq]

          case outcome&.type
          when Events::TIMER_CANCELLED
            replay_cancelled_wait_timer(outcome, signal_names)
          when Events::TIMER_FIRED
            resolve_fired_wait_timer(outcome, signal_names)
          else
            resolve_pending_wait_timer(event, signal_names)
          end
        end

        # @api private
        # @since 0.1.0
        def replay_cancelled_wait_timer(outcome, signal_names)
          sig_evt = next_command_event
          if outcome.data["reason"] == "cancelled" ||
             (sig_evt&.type != Events::SIGNAL_CONSUMED && cancel_requested?)
            advance_time(outcome.recorded_at)
            raise CancelledError, cancel_reason
          end

          assert_event_type!(sig_evt, Events::SIGNAL_CONSUMED, actual: "SignalConsumed(#{signal_names.inspect})")
          replay_consumed_signal(sig_evt, signal_names)
        end

        # @api private
        # @since 0.1.0
        def resolve_fired_wait_timer(outcome, signal_names)
          sig_evt = next_command_event
          if sig_evt&.type == Events::SIGNAL_CONSUMED
            return replay_consumed_signal(sig_evt, signal_names)
          end

          earlier = find_unconsumed_signal(signal_names, before_seq: outcome.seq)
          return consume_signal_event(earlier) if earlier

          advance_time(outcome.recorded_at)
          nil
        end

        # @api private
        # @since 0.1.0
        def resolve_pending_wait_timer(timer_event, signal_names)
          sig_evt = find_unconsumed_signal(signal_names)
          if sig_evt
            unless @read_only
              emit_command(Commands::CancelTimer.new(scheduled_seq: timer_event.seq, reason: "signal"))
            end
            return consume_signal_event(sig_evt)
          end

          if !shielded? && cancel_requested?
            unless @read_only
              emit_command(Commands::CancelTimer.new(scheduled_seq: timer_event.seq, reason: "cancelled"))
            end
            raise CancelledError, cancel_reason
          end

          wait_yield!
        end

        # @api private
        # @since 0.1.0
        def handle_unexpected_wait_event(event, signal_names)
          raise NonDeterminismError,
            "Non-determinism at seq #{event.seq}: expected #{event.type}, " \
            "got wait_for(#{signal_names.inspect})"
        end

        # @api private
        # @since 0.1.0
        def execute_new_wait(signal_names, timeout_sec)
          sig_evt = find_unconsumed_signal(signal_names)
          return consume_signal_event(sig_evt) if sig_evt

          pause_for_read_only!
          deliver_cancel_if_requested!
          if timeout_sec
            emit_command(Commands::ScheduleTimer.new(duration: timeout_sec, fire_at: @current_time + timeout_sec))
          end
          wait_yield!
        end

        # @api private
        # @since 0.1.0
        def find_unconsumed_signal(signal_names, before_seq: nil)
          @signals.find do |evt|
            next false if @consumed_signal_seqs.key?(evt.seq)
            next false if before_seq && evt.seq >= before_seq

            signal_names.include?(evt.data["name"].to_sym)
          end
        end

        # @api private
        # @since 0.1.0
        def consume_signal_event(sig_evt)
          @consumed_signal_seqs[sig_evt.seq] = true
          advance_time(sig_evt.recorded_at)
          unless @read_only
            emit_command(
              Commands::ConsumeSignal.new(
                signal_id: sig_evt.data["signal_id"],
                name: sig_evt.data["name"],
                signal_seq: sig_evt.seq
              )
            )
          end
          Signal.new(
            id: sig_evt.data["signal_id"],
            name: sig_evt.data["name"],
            data: sig_evt.data["payload"],
            received_at: sig_evt.recorded_at
          )
        end

        # @api private
        # @since 0.1.0
        def build_signal_from_consumed(consumed_event)
          original = @signals_by_seq[consumed_event.data["signal_seq"]]
          Signal.new(
            id: consumed_event.data["signal_id"],
            name: consumed_event.data["name"],
            data: original ? original.data["payload"] : nil,
            received_at: original ? original.recorded_at : consumed_event.recorded_at
          )
        end

        # @api private
        # @since 0.1.0
        def assert_event_type!(event, expected_type, actual:)
          if event.nil?
            raise NonDeterminismError, "Non-determinism: history ended unexpectedly before #{actual}"
          end
          return if event.type == expected_type

          raise NonDeterminismError,
            "Non-determinism at seq #{event.seq}: expected #{event.type}, got #{actual}"
        end

        # @api private
        # @since 0.1.0
        def validate_json!(value, label:)
          result = Values.validate_and_normalize(value, label: label)
          raise FaultSignal.new(result.failure, close_reason: "faulted") if result.failure?

          result.value!
        end

        # @api private
        # @since 0.1.0
        def validate_duration!(value, label:)
          unless (value.is_a?(Integer) || value.is_a?(Float)) &&
                 value.finite? && value >= 0 && value <= Timeouts::MAX_SECONDS
            detail = "#{label} must be a finite non-negative number of seconds, got #{value.inspect}"
            raise FaultSignal.new(Problem.validation(detail: detail))
          end

          value.to_f
        end

        # @api private
        # @since 0.1.0
        def normalize_signal_names!(names)
          if names.empty?
            raise FaultSignal.new(Problem.validation(detail: "wait_for requires at least one signal name"))
          end

          names.map do |name|
            unless (name.is_a?(Symbol) || name.is_a?(String)) && !name.to_s.empty?
              raise FaultSignal.new(
                Problem.validation(detail: "signal name must be a non-empty Symbol or String, got #{name.inspect}")
              )
            end

            name.to_sym
          end
        end
      end
    end
  end
end
