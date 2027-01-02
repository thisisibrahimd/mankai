# frozen_string_literal: true

require "digest"
require "dry/monads"
require "openssl"

module Mankai
  module Workflows
    module Engine
      # Runs fenced activity attempts, enforces activity timeouts (including heartbeat timeouts),
      # provides thread-local {ActivityContext} for heartbeats and async completion tokens, and
      # runs activity interceptors on behalf of {Executor}.
      #
      # @api private
      # @since 0.1.0
      class ActivityRunner
        include Dry::Monads[:result]

        # Valid base64url token format (at least 256 random bits = 43 base64url chars).
        #
        # @api private
        # @since 0.1.0
        TOKEN_PATTERN = /\A[A-Za-z0-9_-]{43,128}\z/
        private_constant :TOKEN_PATTERN

        # @param store [Store]
        # @param registry [Registry]
        # @param dispatcher [Dispatcher]
        # @param instrumenter [Instrumenter]
        # @param logger [Object, nil]
        # @param clock [#call]
        # @param monotonic_clock [#call]
        # @param random [#rand]
        # @param activity_interceptors [Array<#call>]
        #
        # @api private
        # @since 0.1.0
        def initialize(
          store:,
          registry:,
          dispatcher:,
          instrumenter: Instrumenter::NULL,
          logger: nil,
          clock: -> { Time.now.utc },
          monotonic_clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) },
          random: Random.new,
          activity_interceptors: []
        )
          @store = store
          @registry = registry
          @dispatcher = dispatcher
          @instrumenter = instrumenter
          @logger = logger
          @clock = clock
          @monotonic_clock = monotonic_clock
          @random = random
          @activity_interceptors = activity_interceptors.dup.freeze
        end

        # Executes one fenced activity attempt, applying suspension hold, heartbeats, async
        # completion, interceptors, and {RetryPolicy} on raised errors.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def execute(workflow_id:, run_id:, seq:, attempt:, input:, time_limit: nil)
          if @store.suspended?(workflow_id: workflow_id) &&
             @store.hold_activity_attempt(run_id: run_id, seq: seq, attempt: attempt)
            return Success(:held)
          end

          started_at = utc_now
          started_mono = @monotonic_clock.call
          record = @store.claim_activity_attempt(run_id: run_id, seq: seq, attempt: attempt, started_at: started_at)
          return Success(:stale) unless record

          schedule_start_to_close_watchdog(workflow_id: workflow_id, record: record, started_at: started_at)
          publish_activity_started(workflow_id: workflow_id, record: record)

          resolved = @registry.resolve_activity(record.key)
          if resolved.failure?
            return record_terminal_failure(
              workflow_id: workflow_id,
              record: record,
              problem: resolved.failure,
              started_mono: started_mono
            )
          end

          run_resolved_activity(
            workflow_id: workflow_id,
            record: record,
            activity: resolved.value!,
            input: input,
            time_limit: time_limit,
            started_mono: started_mono
          )
        end

        # Completes an async activity externally using its one-time completion token.
        #
        # @param token [Object]
        # @param result [Object]
        # @return [Dry::Monads::Result] Success(nil), Failure(:invalid_token), or Failure[:invalid_result, Problem]
        #
        # @api private
        # @since 0.1.0
        def complete_by_token(token:, result:)
          digest, run, record = resolve_token_target(token)
          return Failure(:invalid_token) unless digest

          validated = Values.validate_and_normalize(result, label: "activity #{record.key} async result")
          return Failure[:invalid_result, validated.failure] if validated.failure?

          started_mono = @monotonic_clock.call
          with_locked_async_target(run, record, digest) do |open_run|
            res = commit_success(open_run: open_run, record: record, value: validated.value!,
              started_mono: started_mono)
            res == Success(:completed) ? Success(nil) : Failure(:invalid_token)
          end
        end

        # Fails an async activity externally using its one-time completion token.
        #
        # @param token [Object]
        # @param problem [Problem, Hash, String, Exception]
        # @return [Dry::Monads::Result] Success(nil) or Failure(:invalid_token)
        #
        # @api private
        # @since 0.1.0
        def fail_by_token(token:, problem:)
          digest, run, record = resolve_token_target(token)
          return Failure(:invalid_token) unless digest

          coerced = coerce_async_problem(problem, record.key)
          started_mono = @monotonic_clock.call
          with_locked_async_target(run, record, digest) do |open_run|
            res = commit_problem_failure(open_run: open_run, record: record, problem: coerced,
              started_mono: started_mono)
            res == Success(:failed) ? Success(nil) : Failure(:invalid_token)
          end
        end

        # Enforces schedule-to-start, start-to-close, schedule-to-close, and heartbeat deadlines
        # for an activity attempt.
        #
        # @return [Dry::Monads::Result]
        #
        # @api private
        # @since 0.1.0
        def check_timeout(workflow_id:, run_id:, seq:, attempt:)
          now = utc_now
          record = @store.find_activity(run_id: run_id, seq: seq)
          return Success(:noop) unless active_attempt?(record, attempt)

          timeouts = Timeouts.from_h(record.timeouts)
          expired_kind = expired_timeout_kind(record, timeouts, now)
          unless expired_kind
            reschedule_next_watchdog(workflow_id: workflow_id, record: record, timeouts: timeouts, now: now)
            return Success(:rescheduled)
          end

          handle_timeout(workflow_id: workflow_id, record: record, kind: expired_kind, timeouts: timeouts, now: now)
        end

        # Computes the earliest applicable deadline for a scheduled or running activity.
        #
        # @param timeouts [Timeouts]
        # @param first_scheduled_at [Time]
        # @param scheduled_at [Time]
        # @param started_at [Time, nil]
        # @param heartbeat_at [Time, nil]
        # @return [Time, nil]
        #
        # @api private
        # @since 0.1.0
        def earliest_deadline(timeouts:, first_scheduled_at:, scheduled_at:, started_at: nil, heartbeat_at: nil)
          deadlines = []
          deadlines << (first_scheduled_at + timeouts.schedule_to_close) if timeouts.schedule_to_close
          if started_at
            append_running_deadlines(deadlines, timeouts: timeouts, started_at: started_at, heartbeat_at: heartbeat_at)
          elsif timeouts.schedule_to_start
            deadlines << (scheduled_at + timeouts.schedule_to_start)
          end
          deadlines.min
        end

        private

        # @api private
        # @since 0.1.0
        def resolve_token_target(token)
          digest = validate_and_digest_token(token)
          return nil unless digest

          found = @store.find_activity_by_token_digest(token_digest: digest)
          return nil unless found

          run, record = found
          return nil unless secure_digest_match?(record.token_digest, digest)

          [digest, run, record]
        end

        # @api private
        # @since 0.1.0
        def with_locked_async_target(run, record, digest)
          @store.transaction do
            @store.with_open_run_lock(run.workflow_id) do |open_run|
              return Failure(:invalid_token) unless valid_async_target?(open_run, record, digest)

              yield open_run
            end
          end
        end

        # @api private
        # @since 0.1.0
        def append_running_deadlines(deadlines, timeouts:, started_at:, heartbeat_at:)
          deadlines << (started_at + timeouts.start_to_close) if timeouts.start_to_close
          return unless timeouts.heartbeat

          deadlines << ((heartbeat_at || started_at) + timeouts.heartbeat)
        end

        # @api private
        # @since 0.1.0
        def validate_and_digest_token(token)
          return nil unless token.is_a?(String)
          return nil unless token.encoding.ascii_compatible? && token.valid_encoding?
          return nil unless TOKEN_PATTERN.match?(token)

          Digest::SHA256.hexdigest(token)
        end

        # @api private
        # @since 0.1.0
        def secure_digest_match?(stored, presented)
          return false unless stored.is_a?(String) && presented.is_a?(String)
          return false unless stored.bytesize == presented.bytesize

          OpenSSL.fixed_length_secure_compare(stored, presented)
        end

        # @api private
        # @since 0.1.0
        def valid_async_target?(open_run, record, digest)
          return false unless open_run && open_run.run_id == record.run_id && open_run.open?

          current = @store.find_activity(run_id: record.run_id, seq: record.seq)
          current && current.status == "running" && current.attempt == record.attempt &&
            secure_digest_match?(current.token_digest, digest)
        end

        # @api private
        # @since 0.1.0
        def coerce_async_problem(problem, key)
          case problem
          when Problem then problem
          when Hash then Problem.from_h(problem) || Problem.activity(detail: "Activity #{key} failed")
          when Exception then Problem.from_exception(problem, type: "activity", status: 500)
          else Problem.activity(detail: problem.nil? ? "Activity #{key} failed" : problem.to_s)
          end
        end

        # @api private
        # @since 0.1.0
        def run_resolved_activity(workflow_id:, record:, activity:, input:, time_limit:, started_mono:)
          timeouts = Timeouts.from_h(record.timeouts)
          metadata = load_started_metadata(record.run_id)
          act_ctx = ActivityContext.new(
            workflow_id: workflow_id,
            record: record,
            store: @store,
            clock: @clock,
            monotonic_clock: @monotonic_clock,
            heartbeat_timeout: timeouts.heartbeat,
            metadata: metadata
          )

          if activity.class.config.transactional
            execute_transactional(
              workflow_id: workflow_id,
              record: record,
              activity: activity,
              input: input,
              time_limit: time_limit,
              started_mono: started_mono,
              act_ctx: act_ctx,
              metadata: metadata
            )
          else
            execute_non_transactional(
              workflow_id: workflow_id,
              record: record,
              activity: activity,
              input: input,
              time_limit: time_limit,
              started_mono: started_mono,
              act_ctx: act_ctx,
              metadata: metadata
            )
          end
        end

        # @api private
        # @since 0.1.0
        def execute_non_transactional(workflow_id:, record:, activity:, input:, time_limit:, started_mono:,
                                      act_ctx:, metadata:)
          activity_error = nil
          outcome =
            begin
              invoke_with_context_and_interceptors(
                workflow_id: workflow_id, record: record, activity: activity,
                input: input, time_limit: time_limit, act_ctx: act_ctx, metadata: metadata
              )
            rescue StandardError => exception
              activity_error = exception
              nil
            end

          if activity_error
            return handle_activity_exception(
              workflow_id: workflow_id,
              record: record,
              input: input,
              exception: activity_error,
              started_mono: started_mono
            )
          end

          return Success(:async_pending) if act_ctx.async_completion?

          record_activity_return(
            workflow_id: workflow_id,
            record: record,
            outcome: outcome,
            started_mono: started_mono
          )
        end

        # @api private
        # @since 0.1.0
        def execute_transactional(workflow_id:, record:, activity:, input:, time_limit:, started_mono:,
                                  act_ctx:, metadata:)
          activity_error = nil
          tx_result = nil
          rolled_back_stale = false

          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              unless running_open_attempt?(open_run, record)
                rolled_back_stale = true
                raise Store::Rollback
              end

              outcome =
                begin
                  invoke_with_context_and_interceptors(
                    workflow_id: workflow_id, record: record, activity: activity,
                    input: input, time_limit: time_limit, act_ctx: act_ctx, metadata: metadata
                  )
                rescue StandardError => exception
                  activity_error = exception
                  raise Store::Rollback
                end

              if act_ctx.async_completion?
                tx_result = Success(:async_pending)
                next
              end

              tx_result = commit_activity_return_unlocked(
                open_run: open_run,
                record: record,
                outcome: outcome,
                started_mono: started_mono
              )
              if tx_result == Success(:stale)
                rolled_back_stale = true
                raise Store::Rollback
              end
            end
          end

          return Success(:stale) if rolled_back_stale
          return tx_result unless activity_error

          handle_activity_exception(
            workflow_id: workflow_id,
            record: record,
            input: input,
            exception: activity_error,
            started_mono: started_mono
          )
        end

        # @api private
        # @since 0.1.0
        def invoke_with_context_and_interceptors(workflow_id:, record:, activity:, input:, time_limit:,
                                                 act_ctx:, metadata:)
          int_ctx = InterceptorContext.new(
            phase: :activity,
            operation: :execute,
            workflow_id: workflow_id,
            run_id: record.run_id,
            activity_key: record.key,
            attempt: record.attempt,
            metadata: metadata
          )
          ActivityContext.with_current(act_ctx) do
            InterceptorContext.run_chain(@activity_interceptors, int_ctx) do |_ctx|
              invoke_activity(activity, input, time_limit: time_limit)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def load_started_metadata(run_id)
          first = @store.load_events(run_id).first
          first && first.type == Events::WORKFLOW_STARTED ? (first.data["metadata"] || {}) : {}
        end

        # @api private
        # @since 0.1.0
        def running_open_attempt?(open_run, record)
          return false unless open_run && open_run.run_id == record.run_id && open_run.open?

          current = @store.find_activity(run_id: record.run_id, seq: record.seq)
          current && current.attempt == record.attempt && current.status == "running"
        end

        # @api private
        # @since 0.1.0
        def invoke_activity(activity, input, time_limit:)
          kwargs = symbolize_keys(input)
          effective_limit = resolve_effective_time_limit(activity, time_limit)
          kwargs[:time_limit] = effective_limit if !effective_limit.nil? && accepts_time_limit?(activity)
          kwargs.empty? ? activity.call : activity.call(**kwargs)
        end

        # @api private
        # @since 0.1.0
        def resolve_effective_time_limit(activity, time_limit)
          has_caller_limit = !time_limit.nil? && !(time_limit.respond_to?(:seconds) && time_limit.seconds.nil?)
          return time_limit if has_caller_limit

          configured = activity.class.config.timeout
          return time_limit if configured.nil?
          return configured unless defined?(Mankai::Jobs::TimeLimit)

          Mankai::Jobs::TimeLimit.new(configured, label: activity.class)
        end

        # @api private
        # @since 0.1.0
        def accepts_time_limit?(activity)
          keyword_kinds = %i[key keyreq]
          activity.method(:call).parameters.any? do |kind, name|
            keyword_kinds.include?(kind) && name == :time_limit
          end
        end

        # @api private
        # @since 0.1.0
        def record_activity_return(workflow_id:, record:, outcome:, started_mono:)
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:stale) unless open_run && open_run.run_id == record.run_id

              commit_activity_return_unlocked(
                open_run: open_run,
                record: record,
                outcome: outcome,
                started_mono: started_mono
              )
            end
          end
        end

        # @api private
        # @since 0.1.0
        def commit_activity_return_unlocked(open_run:, record:, outcome:, started_mono:)
          if outcome.is_a?(Dry::Monads::Result::Failure)
            return commit_business_failure(open_run: open_run, record: record, failure_value: outcome.failure,
              started_mono: started_mono)
          end

          raw_value = outcome.is_a?(Dry::Monads::Result::Success) ? outcome.value! : outcome
          validated = Values.validate_and_normalize(raw_value, label: "activity #{record.key} result")
          if validated.failure?
            return commit_problem_failure(open_run: open_run, record: record, problem: validated.failure,
              started_mono: started_mono)
          end

          commit_success(open_run: open_run, record: record, value: validated.value!, started_mono: started_mono)
        end

        # @api private
        # @since 0.1.0
        def commit_success(open_run:, record:, value:, started_mono:)
          now = utc_now
          completed = @store.complete_activity_attempt(
            run_id: record.run_id,
            seq: record.seq,
            attempt: record.attempt,
            closed_at: now
          )
          return Success(:stale) unless completed

          @store.append_events(
            record.run_id,
            [{type: Events::ACTIVITY_COMPLETED, data: {"scheduled_seq" => record.seq, "result" => value},
              recorded_at: now}]
          )
          enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: open_run.workflow_id)
          duration_ms = elapsed_ms(started_mono)
          @store.after_commit do
            @instrumenter.publish("activity.completed") do
              activity_payload(open_run.workflow_id, record, duration_ms: duration_ms)
            end
          end
          Success(:completed)
        end

        # @api private
        # @since 0.1.0
        def commit_business_failure(open_run:, record:, failure_value:, started_mono:)
          encoded = Context.encode_failure(failure_value)
          if encoded.failure?
            return commit_problem_failure(open_run: open_run, record: record, problem: encoded.failure,
              started_mono: started_mono)
          end

          now = utc_now
          failed = @store.fail_activity_attempt(
            run_id: record.run_id, seq: record.seq, attempt: record.attempt,
            status: "failed", closed_at: now, last_error: encoded.value!
          )
          return Success(:stale) unless failed

          record_activity_failure_event(
            open_run: open_run,
            record: record,
            data: {"scheduled_seq" => record.seq, "failure" => encoded.value!},
            now: now,
            started_mono: started_mono
          )
        end

        # @api private
        # @since 0.1.0
        def commit_problem_failure(open_run:, record:, problem:, started_mono:, status: "failed",
                                   event_name: "activity.faulted")
          now = utc_now
          failed = @store.fail_activity_attempt(
            run_id: record.run_id, seq: record.seq, attempt: record.attempt,
            status: status, closed_at: now, last_error: problem.to_h
          )
          return Success(:stale) unless failed

          record_activity_failure_event(
            open_run: open_run,
            record: record,
            data: {"scheduled_seq" => record.seq, "error" => problem.to_h},
            now: now,
            started_mono: started_mono,
            event_name: event_name,
            error_type: problem.type
          )
        end

        # @api private
        # @since 0.1.0
        def record_activity_failure_event(open_run:, record:, data:, now:, started_mono:,
                                          event_name: "activity.faulted", error_type: nil)
          @store.append_events(record.run_id, [{type: Events::ACTIVITY_FAILED, data: data, recorded_at: now}])
          enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: open_run.workflow_id)
          duration_ms = elapsed_ms(started_mono)
          @store.after_commit do
            @instrumenter.publish(event_name) do
              extra = {duration_ms: duration_ms}
              extra[:error_type] = error_type if error_type
              activity_payload(open_run.workflow_id, record, **extra)
            end
          end
          Success(:failed)
        end

        # @api private
        # @since 0.1.0
        def enqueue_task_for_run(open_run)
          workflow_result = @registry.resolve_workflow(open_run.type)
          priority = workflow_result.success? ? workflow_result.value!.class.config.task_priority : nil
          @dispatcher.enqueue_workflow_task(
            workflow_id: open_run.workflow_id,
            run_id: open_run.run_id,
            queue: open_run.queue,
            priority: priority
          )
        end

        # @api private
        # @since 0.1.0
        def handle_activity_exception(workflow_id:, record:, input:, exception:, started_mono:)
          if exception.is_a?(CancelledError)
            return record_activity_cancelled(workflow_id: workflow_id, record: record, reason: exception.reason)
          end

          now = utc_now
          timeouts = Timeouts.from_h(record.timeouts)
          if schedule_to_close_exceeded?(record, timeouts, now)
            return record_terminal_failure(
              workflow_id: workflow_id, record: record,
              problem: Problem.timeout(detail: "Activity #{record.key} exceeded schedule_to_close timeout"),
              started_mono: started_mono, status: "timed_out", event_name: "activity.timed_out"
            )
          end

          problem = Problem.from_exception(exception, type: "activity", status: 500)
          retried = maybe_schedule_exception_retry(
            workflow_id: workflow_id, record: record, input: input,
            exception: exception, timeouts: timeouts, problem: problem, now: now
          )
          return retried if retried

          record_terminal_failure(
            workflow_id: workflow_id, record: record, problem: problem, started_mono: started_mono
          )
        end

        # @api private
        # @since 0.1.0
        def record_activity_cancelled(workflow_id:, record:, reason:)
          now = utc_now
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:stale) unless open_run && open_run.run_id == record.run_id

              cancelled = @store.fail_activity_attempt(
                run_id: record.run_id,
                seq: record.seq,
                attempt: record.attempt,
                status: "cancelled",
                closed_at: now,
                last_error: nil
              )
              return Success(:stale) unless cancelled

              data = {"scheduled_seq" => record.seq}
              data["reason"] = reason if reason
              @store.append_events(record.run_id, [{type: Events::ACTIVITY_CANCELLED, data: data, recorded_at: now}])
              enqueue_task_for_run(open_run) unless @store.suspended?(workflow_id: open_run.workflow_id)
              @store.after_commit do
                @instrumenter.publish("activity.cancelled") { activity_payload(workflow_id, record) }
              end
              Success(:cancelled)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def maybe_schedule_exception_retry(workflow_id:, record:, input:, exception:, timeouts:, problem:, now:)
          policy = RetryPolicy.from_h(record.retry_policy)
          return nil unless policy.retry?(
            attempt: record.attempt,
            error_class: exception.class,
            elapsed: now - record.first_scheduled_at,
            attempt_elapsed: record.started_at ? (now - record.started_at) : 0.0
          )

          wait = policy.delay_for(record.attempt, random: @random)
          retry_at = now + wait
          return nil if schedule_to_close_exceeded?(record, timeouts, retry_at)

          schedule_retry(
            workflow_id: workflow_id, record: record, input: input,
            timeouts: timeouts, retry_at: retry_at, wait: wait, problem: problem
          )
        end

        # @api private
        # @since 0.1.0
        def schedule_retry(workflow_id:, record:, input:, timeouts:, retry_at:, wait:, problem:)
          next_attempt = record.attempt + 1
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:stale) unless open_run && open_run.run_id == record.run_id && open_run.open?

              rescheduled = @store.reschedule_activity_attempt(
                run_id: record.run_id,
                seq: record.seq,
                attempt: record.attempt,
                next_attempt: next_attempt,
                scheduled_at: retry_at,
                last_error: problem.to_h
              )
              return Success(:stale) unless rescheduled

              enqueue_retry_jobs(
                workflow_id: workflow_id, record: record, next_attempt: next_attempt,
                input: input, timeouts: timeouts, retry_at: retry_at
              )
              @store.after_commit do
                @instrumenter.publish("activity.retried") do
                  activity_payload(workflow_id, record, next_attempt: next_attempt, wait_seconds: wait)
                end
              end
            end
          end
          Success(:retried)
        end

        # @api private
        # @since 0.1.0
        def enqueue_retry_jobs(workflow_id:, record:, next_attempt:, input:, timeouts:, retry_at:)
          @dispatcher.enqueue_activity_task(
            workflow_id: workflow_id,
            run_id: record.run_id,
            seq: record.seq,
            attempt: next_attempt,
            input: input,
            queue: record.queue,
            at: retry_at
          )
          deadline = earliest_deadline(
            timeouts: timeouts,
            first_scheduled_at: record.first_scheduled_at,
            scheduled_at: retry_at
          )
          return unless deadline

          @dispatcher.enqueue_activity_watchdog(
            workflow_id: workflow_id,
            run_id: record.run_id,
            seq: record.seq,
            attempt: next_attempt,
            at: deadline
          )
        end

        # @api private
        # @since 0.1.0
        def record_terminal_failure(workflow_id:, record:, problem:, started_mono:, status: "failed",
                                    event_name: "activity.faulted")
          @store.transaction do
            @store.with_open_run_lock(workflow_id) do |open_run|
              return Success(:stale) unless open_run && open_run.run_id == record.run_id

              commit_problem_failure(
                open_run: open_run,
                record: record,
                problem: problem,
                started_mono: started_mono,
                status: status,
                event_name: event_name
              )
            end
          end
        end

        # @api private
        # @since 0.1.0
        def handle_timeout(workflow_id:, record:, kind:, timeouts:, now:)
          problem = Problem.timeout(
            detail: "Activity #{record.key} timed out (#{kind})",
            details: {"activity" => record.key, "timeout" => kind.to_s, "attempt" => record.attempt}
          )
          policy = RetryPolicy.from_h(record.retry_policy)
          can_retry = kind != :schedule_to_close && policy.retry?(
            attempt: record.attempt,
            error_type: "timeout",
            elapsed: now - record.first_scheduled_at,
            attempt_elapsed: record.started_at ? (now - record.started_at) : 0.0
          )

          if can_retry
            wait = policy.delay_for(record.attempt, random: @random)
            retry_at = now + wait
            unless schedule_to_close_exceeded?(record, timeouts, retry_at)
              input = load_activity_input(record)
              return schedule_retry(
                workflow_id: workflow_id,
                record: record,
                input: input,
                timeouts: timeouts,
                retry_at: retry_at,
                wait: wait,
                problem: problem
              )
            end
          end

          record_terminal_failure(
            workflow_id: workflow_id,
            record: record,
            problem: problem,
            started_mono: @monotonic_clock.call,
            status: "timed_out",
            event_name: "activity.timed_out"
          )
        end

        # @api private
        # @since 0.1.0
        def load_activity_input(record)
          event = @store.load_events(record.run_id).find { |evt| evt.seq == record.seq }
          event ? (event.data["input"] || {}) : {}
        end

        # @api private
        # @since 0.1.0
        def active_attempt?(record, attempt)
          !record.nil? && record.attempt == attempt && %w[scheduled running].include?(record.status)
        end

        # @api private
        # @since 0.1.0
        def expired_timeout_kind(record, timeouts, now)
          return :schedule_to_close if schedule_to_close_exceeded?(record, timeouts, now)
          return :schedule_to_start if schedule_to_start_exceeded?(record, timeouts, now)
          return :start_to_close if start_to_close_exceeded?(record, timeouts, now)
          return :heartbeat if heartbeat_exceeded?(record, timeouts, now)

          nil
        end

        # @api private
        # @since 0.1.0
        def schedule_to_start_exceeded?(record, timeouts, now)
          record.status == "scheduled" && !timeouts.schedule_to_start.nil? &&
            now >= record.scheduled_at + timeouts.schedule_to_start
        end

        # @api private
        # @since 0.1.0
        def start_to_close_exceeded?(record, timeouts, now)
          record.status == "running" && !record.started_at.nil? && !timeouts.start_to_close.nil? &&
            now >= record.started_at + timeouts.start_to_close
        end

        # @api private
        # @since 0.1.0
        def heartbeat_exceeded?(record, timeouts, now)
          return false unless record.status == "running" && !timeouts.heartbeat.nil?

          base = record.heartbeat_at || record.started_at
          !base.nil? && now >= base + timeouts.heartbeat
        end

        # @api private
        # @since 0.1.0
        def schedule_to_close_exceeded?(record, timeouts, time)
          !timeouts.schedule_to_close.nil? && time >= record.first_scheduled_at + timeouts.schedule_to_close
        end

        # @api private
        # @since 0.1.0
        def schedule_start_to_close_watchdog(workflow_id:, record:, started_at:)
          timeouts = Timeouts.from_h(record.timeouts)
          return unless timeouts.start_to_close || timeouts.heartbeat

          deadline = earliest_deadline(
            timeouts: timeouts,
            first_scheduled_at: record.first_scheduled_at,
            scheduled_at: record.scheduled_at,
            started_at: started_at,
            heartbeat_at: record.heartbeat_at
          )
          return unless deadline

          @dispatcher.enqueue_activity_watchdog(
            workflow_id: workflow_id,
            run_id: record.run_id,
            seq: record.seq,
            attempt: record.attempt,
            at: deadline
          )
        end

        # @api private
        # @since 0.1.0
        def reschedule_next_watchdog(workflow_id:, record:, timeouts:, now:)
          deadline = earliest_deadline(
            timeouts: timeouts,
            first_scheduled_at: record.first_scheduled_at,
            scheduled_at: record.scheduled_at,
            started_at: record.started_at,
            heartbeat_at: record.heartbeat_at
          )
          return unless deadline && deadline > now

          @dispatcher.enqueue_activity_watchdog(
            workflow_id: workflow_id,
            run_id: record.run_id,
            seq: record.seq,
            attempt: record.attempt,
            at: deadline
          )
        end

        # @api private
        # @since 0.1.0
        def publish_activity_started(workflow_id:, record:)
          @instrumenter.publish("activity.started") do
            activity_payload(workflow_id, record)
          end
        end

        # @api private
        # @since 0.1.0
        def activity_payload(workflow_id, record, **extra)
          {
            workflow_id: workflow_id,
            run_id: record.run_id,
            seq: record.seq,
            activity: record.key,
            queue: record.queue,
            attempt: record.attempt
          }.merge(extra)
        end

        # @api private
        # @since 0.1.0
        def symbolize_keys(hash)
          return {} unless hash.is_a?(Hash)

          hash.each_with_object({}) { |(k, v), out| out[k.to_sym] = Values.deep_dup(v) }
        end

        # @api private
        # @since 0.1.0
        def elapsed_ms(started_mono)
          ((@monotonic_clock.call - started_mono) * 1000.0).round(3)
        end

        # @api private
        # @since 0.1.0
        def utc_now
          @clock.call.getutc
        end
      end
    end
  end
end
