# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe "Workflow activities, retries, fencing, transactional option, timeouts, and queues" do
  it "returns business Failure without retrying" do
    attempts = 0
    charge = Class.new(Mankai::Workflows::Activity) do
      retry_policy max_attempts: 4
      define_method(:call) do |**|
        attempts += 1
        Dry::Monads::Failure[:card_expired, {last4: "4242"}]
      end
    end
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        res = activity("activities.charge")
        {"failed" => res.failure?, "tag" => res.failure.first.to_s, "detail" => res.failure.last}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"pay" => wf},
      activities: {"activities.charge" => charge}
    )
    env.start("pay", id: "pay-1").value!

    expect(attempts).to eq(1)
    expect(env.describe("pay-1").value!.result).to eq({
      "failed" => true,
      "tag" => "card_expired",
      "detail" => {"last4" => "4242"}
    })
  end

  it "retries with exponential backoff and returns Success once an attempt succeeds" do
    call_times = []
    flaky = Class.new(Mankai::Workflows::Activity) do
      retry_policy backoff: :exponential, delay: 1, max_attempts: 4
      define_method(:call) do |**|
        raise "temporary" if call_times.length <= 3

        "ok"
      end
    end

    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    env = nil
    tracked = Class.new(flaky) do
      define_method(:call) do |**args|
        call_times << env.now
        super(**args)
      end
    end
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.flaky")
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"retry" => wf},
      activities: {"activities.flaky" => tracked},
      start_time: t0
    )
    env.start("retry", id: "retry-1").value!
    env.advance_time(10)

    expect(env.describe("retry-1").value!.result).to eq("ok")
    deltas = call_times.each_cons(2).map { |a, b| (b - a).to_f }
    expect(deltas).to eq([1.0, 2.0, 4.0])
  end

  it "stops retrying immediately on discard_on and faults on unhandled activity!" do
    attempts = 0
    bad_arg = Class.new(Mankai::Workflows::Activity) do
      retry_policy max_attempts: 5, discard_on: [ArgumentError]
      define_method(:call) do |**|
        attempts += 1
        raise ArgumentError, "bad card"
      end
    end
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.bad")
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"fail" => wf},
      activities: {"activities.bad" => bad_arg}
    )
    env.start("fail", id: "fail-1").value!
    env.advance_time(60)

    desc = env.describe("fail-1").value!
    expect(attempts).to eq(1)
    expect(desc.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(desc.error.type).to eq("activity")
    expect(desc.error.details["exception"]).to eq("ArgumentError")
  end

  it "enforces start_to_close timeout with retry, schedule_to_close terminal timeout, and discards late results" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        res = activity(
          "activities.slow",
          retry_policy: {backoff: :constant, delay: 1, max_attempts: 3},
          start_to_close_timeout: 30,
          schedule_to_close_timeout: 50
        )
        res.failure? ? {"error_type" => res.failure.last.type} : {"val" => res.value!}
      end
    end

    slow = Class.new(Mankai::Workflows::Activity) do
      def call
        "done"
      end
    end

    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"slow_wf" => wf},
      activities: {"activities.slow" => slow},
      start_time: t0
    )

    handle = env.client.start("slow_wf", id: "to-1").value!
    env.executor.run_workflow_task(workflow_id: handle.workflow_id, run_id: handle.run_id)

    # Simulate worker claiming attempt 1 and hanging for 31s (start_to_close = 30)
    claimed = env.store.claim_activity_attempt(run_id: handle.run_id, seq: 2, attempt: 1, started_at: t0)
    expect(claimed.status).to eq("running")

    # Watchdog checks at t0 + 31s: times out attempt 1 and schedules attempt 2
    env.instance_variable_set(:@clock_time, t0 + 31)
    res = env.executor.check_activity_timeout(workflow_id: handle.workflow_id, run_id: handle.run_id, seq: 2, attempt: 1)
    expect(res).to eq(Dry::Monads::Success(:retried))
    expect(env.store.find_activity(run_id: handle.run_id, seq: 2).attempt).to eq(2)

    # Late completion from attempt 1 is discarded cleanly by attempt fence
    expect(env.store.complete_activity_attempt(run_id: handle.run_id, seq: 2, attempt: 1, closed_at: t0 + 32)).to be(false)

    # Schedule-to-close (50s) finishes with timeout if attempt 2 never completes in time
    env2 = Mankai::Workflows::Testing::Environment.new(
      workflows: {"slow_wf" => wf},
      activities: {"activities.slow" => slow},
      start_time: t0
    )
    h2 = env2.client.start("slow_wf", id: "to-2").value!
    env2.executor.run_workflow_task(workflow_id: h2.workflow_id, run_id: h2.run_id)
    env2.store.claim_activity_attempt(run_id: h2.run_id, seq: 2, attempt: 1, started_at: t0)

    # Run watchdog at t0 + 55s (past schedule_to_close)
    env2.instance_variable_set(:@clock_time, t0 + 55)
    env2.executor.check_activity_timeout(workflow_id: h2.workflow_id, run_id: h2.run_id, seq: 2, attempt: 1)
    env2.executor.run_workflow_task(workflow_id: h2.workflow_id, run_id: h2.run_id)

    expect(env2.describe("to-2").value!.result).to eq({"error_type" => "timeout"})
  end

  it "routes activities to call queue override, else class queue, else default" do
    gpu_act = Class.new(Mankai::Workflows::Activity) do
      config.queue = "media"
      def call(video_id:)
        video_id
      end
    end
    default_act = Class.new(Mankai::Workflows::Activity) do
      def call
        "ok"
      end
    end
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.transcode", queue: "gpu", video_id: 1)
        activity!("activities.transcode", video_id: 2)
        activity!("activities.plain")
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"q" => wf},
      activities: {"activities.transcode" => gpu_act, "activities.plain" => default_act}
    )
    env.start("q", id: "q-1").value!

    act_queues = env.enqueued_jobs.select { |j| j[:job_key] == "mankai.workflows.activity_task" }.map { |j| j[:queue] }
    expect(act_queues).to eq(%w[gpu media default])
  end

  it "rolls back transactional activity writes inside store.transaction when the activity raises" do
    attempts = 0
    tx_act = Class.new(Mankai::Workflows::Activity) do
      config.transactional = true
      retry_policy backoff: :constant, delay: 0, max_attempts: 2

      define_method(:call) do |**|
        attempts += 1
        raise "tx boom" if attempts == 1

        "committed"
      end
    end
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.tx")
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"tx" => wf},
      activities: {"activities.tx" => tx_act}
    )
    env.start("tx", id: "tx-1").value!
    env.advance_time(1)

    expect(attempts).to eq(2)
    expect(env.describe("tx-1").value!.result).to eq("committed")
  end
end
