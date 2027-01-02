# frozen_string_literal: true

require "spec_helper"
require "delegate"
require "mankai/workflows/testing"

RSpec.describe Mankai::Workflows do
  include Mankai::Workflows::Testing::Matchers
  describe "heartbeats and heartbeat timeouts" do
    it "throttles heartbeats monotonically, preserves details across retries, and never holds a mutex across DB I/O" do
      mono = 0.0
      seen_details = []
      attempt_num = 0
      lock_held_during_io = false

      export_activity = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do
          attempt_num += 1
          seen_details << heartbeat_details
          if attempt_num == 1
            heartbeat({"row" => 100})
            heartbeat({"row" => 200}) # throttled (monotonic clock unchanged)
            mono += 10.0
            heartbeat({"row" => 5000}) # persisted after throttle interval
            raise "worker crashed"
          end
          {"resumed_from" => heartbeat_details["row"], "done" => true}
        end
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity!(
            "activities.export",
            retry_policy: {max_attempts: 2, delay: 1, backoff: :constant, jitter: 0.0..0.0},
            heartbeat_timeout: 30
          )
        end
      end

      base_store = Mankai::Workflows::Stores::Memory.new
      # Wrap record_activity_heartbeat to verify ActivityContext mutex is NOT locked during DB I/O
      store = Class.new(SimpleDelegator) do
        define_method(:record_activity_heartbeat) do |**kwargs|
          ctx = Mankai::Workflows::ActivityContext.current!
          lock_held_during_io = true if ctx.instance_variable_get(:@mutex).owned?
          __getobj__.record_activity_heartbeat(**kwargs)
        end
      end.new(base_store)

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"exp" => wf},
        activities: {"activities.export" => export_activity},
        store: store,
        monotonic_clock: -> { mono }
      )

      env.start("exp", id: "exp-1").value!
      env.advance_time(2)

      desc = env.describe("exp-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"resumed_from" => 5000, "done" => true})
      expect(seen_details).to eq([nil, {"row" => 5000}])
      expect(lock_held_during_io).to be(false)
    end

    it "times out an activity whose heartbeats stop and retries it" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity!(
            "activities.hung",
            retry_policy: {max_attempts: 2, delay: 1, backoff: :constant, jitter: 0.0..0.0},
            heartbeat_timeout: 30
          )
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"hung" => wf})
      env.stub_activity("activities.hung") { "recovered" }

      handle = env.client.start("hung", id: "hung-1").value!
      env.executor.run_workflow_task(workflow_id: "hung-1", run_id: handle.run_id)
      # Simulate attempt 1 claimed and running without ever finishing or heartbeating
      env.store.claim_activity_attempt(run_id: handle.run_id, seq: 2, attempt: 1, started_at: env.now)

      # Advance past heartbeat_timeout (30s) -> watchdog times out attempt 1 and schedules attempt 2
      env.advance_time(31)
      # Run watchdog check explicitly for attempt 1 at +31s
      env.executor.check_activity_timeout(workflow_id: "hung-1", run_id: handle.run_id, seq: 2, attempt: 1)
      env.advance_time(2)

      desc = env.describe("hung-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq("recovered")
    end

    it "raises CancelledError inside a running activity on heartbeat when the workflow is cancelled" do
      caught_cancel = false
      mono = 0.0
      env = nil

      export_activity = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do
          heartbeat({"row" => 1})
          env.client.cancel("hb-cancel-1", reason: "operator_stop").value!
          mono += 10.0
          begin
            heartbeat({"row" => 2})
          rescue Mankai::Workflows::CancelledError
            caught_cancel = true
            raise
          end
          "should_not_finish"
        end
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity("activities.long_export", heartbeat_timeout: 30)
          "ok"
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"hb_cancel" => wf},
        activities: {"activities.long_export" => export_activity},
        monotonic_clock: -> { mono }
      )

      env.start("hb_cancel", id: "hb-cancel-1").value!
      expect(caught_cancel).to be(true)
      expect(env.describe("hb-cancel-1").value!.status).to eq(Mankai::Workflows::Status::CANCELLED)
    end
  end

  describe "async completion" do
    it "completes and fails activities externally using >=256-bit digest-only one-time tokens" do
      captured_tokens = []
      async_act = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do |order:|
          tok = async_completion!
          captured_tokens << [order, tok]
          nil
        end
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run(order:)
          res = activity("activities.pay", order: order)
          res.success? ? {"paid" => res.value!} : {"failed" => res.failure[1].detail}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"pay" => wf},
        activities: {"activities.pay" => async_act}
      )

      # 1. Success path
      handle = env.start("pay", id: "pay-ok", order: "ord-1").value!
      expect(env.describe("pay-ok").value!.status).to eq(Mankai::Workflows::Status::RUNNING)

      token = captured_tokens.last[1]
      expect(token.bytesize).to be >= 43 # >= 256 bits base64url
      # Store holds SHA-256 digest only, never the plaintext token
      act_row = env.store.find_activity(run_id: handle.run_id, seq: 2)
      expect(act_row.token_digest).to eq(Digest::SHA256.hexdigest(token))
      expect(act_row.token_digest).not_to eq(token)

      expect(env.complete_activity(token, {"paid" => true})).to eq(Dry::Monads::Success(nil))
      expect(env.describe("pay-ok").value!.result).to eq({"paid" => {"paid" => true}})

      # Reuse rejected
      expect(env.complete_activity(token, {"paid" => false})).to eq(Dry::Monads::Failure(:invalid_token))
      expect(env.fail_activity(token, "too late")).to eq(Dry::Monads::Failure(:invalid_token))

      # 2. Failure path
      env.start("pay", id: "pay-fail", order: "ord-2").value!
      fail_token = captured_tokens.last[1]
      expect(env.fail_activity(fail_token, Mankai::Workflows::Problem.runtime(detail: "declined"))).to eq(
        Dry::Monads::Success(nil)
      )
      expect(env.describe("pay-fail").value!.result).to eq({"failed" => "declined"})

      # 3. Run close invalidates token
      env.start("pay", id: "pay-term", order: "ord-3").value!
      term_token = captured_tokens.last[1]
      env.terminate("pay-term", reason: "cancelled").value!
      expect(env.complete_activity(term_token, {"paid" => true})).to eq(Dry::Monads::Failure(:invalid_token))

      # 4. Non-String / malformed tokens return Failure(:invalid_token) without raising
      [nil, 123, "", "   ", {}, [], :sym, "short"].each do |bad|
        expect(env.complete_activity(bad, {})).to eq(Dry::Monads::Failure(:invalid_token))
        expect(env.fail_activity(bad, "err")).to eq(Dry::Monads::Failure(:invalid_token))
      end
    end
  end

  describe "local activities" do
    it "runs inline with TimeLimit, records LocalActivityRecorded, never re-runs on replay, and retries long backoffs via durable timer" do
      calls = 0
      seen_limit = nil

      fast_act = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do |x:, time_limit:|
          calls += 1
          seen_limit = time_limit
          {"v" => x * 10}
        end
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        def run(x:)
          first = local_activity!("activities.fast", x: x)
          wait_for(:go)
          {"first" => first, "after" => true}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"loc" => wf},
        activities: {"activities.fast" => fast_act}
      )

      env.start("loc", id: "loc-1", x: 5).value!
      expect(calls).to eq(1)
      expect(seen_limit).to be_a(Mankai::Jobs::TimeLimit)
      expect(seen_limit.seconds).to eq(10.0)
      # No activity_task was enqueued
      expect(env.enqueued_jobs.none? { |j| j[:job_key] == "mankai.workflows.activity_task" }).to be(true)

      # Signal triggers replay: local activity MUST NOT re-execute
      env.signal("loc-1", :go, "ok").value!
      expect(calls).to eq(1)
      expect(env.describe("loc-1").value!.result).to eq({"first" => {"v" => 50}, "after" => true})
      expect(env.history("loc-1").value!).to be_replayable_by(wf)

      # Long retry delay (> timeout budget) continues via durable timer
      retry_calls = 0
      slow_retry_act = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do
          retry_calls += 1
          raise "retry later" if retry_calls == 1

          "ok_after_timer"
        end
      end
      retry_wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          local_activity!(
            "activities.retry_local",
            retry_policy: {max_attempts: 2, delay: 30, backoff: :constant, jitter: 0.0..0.0},
            timeout: 5
          )
        end
      end

      env2 = Mankai::Workflows::Testing::Environment.new(
        workflows: {"loc_retry" => retry_wf},
        activities: {"activities.retry_local" => slow_retry_act}
      )
      env2.start("loc_retry", id: "lr-1").value!
      expect(retry_calls).to eq(1)
      expect(env2.describe("lr-1").value!.status).to eq(Mankai::Workflows::Status::WAITING)

      env2.advance_time(31)
      expect(retry_calls).to eq(2)
      expect(env2.describe("lr-1").value!.result).to eq("ok_after_timer")
      expect(env2.history("lr-1").value!).to be_replayable_by(retry_wf)
    end
  end
end
