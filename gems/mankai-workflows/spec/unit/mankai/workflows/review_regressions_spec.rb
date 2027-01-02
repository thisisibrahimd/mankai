# frozen_string_literal: true

require "dry/monitor"
require "dry/system"
require "mankai/jobs"
require "mankai/workflows/testing"

RSpec.describe "Workflow review regression specs" do
  include Mankai::Workflows::Testing::Matchers

  it "fires after_commit notifications on execution timeout non-local return (#1)" do
    bus = Dry::Monitor::Notifications.new(:timeout_notif_reg)
    faulted = []
    status_changes = []

    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        self.sleep(3600)
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"t" => wf}, notifications: bus)
    bus.subscribe(:"mankai.workflows.workflow.faulted") { |evt| faulted << evt.payload }
    bus.subscribe(:"mankai.workflows.workflow.status_changed") { |evt| status_changes << evt.payload }
    env.start("t", id: "exec-to-1", execution_timeout: 10).value!
    env.advance_time(15)

    expect(env.describe("exec-to-1").value!.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(faulted.length).to eq(1)
    expect(status_changes.map { |p| p[:to] }).to include(Mankai::Workflows::Status::FAULTED)
  end

  it "replays timed wait_for cancelled and rescued with shielded cleanup without NonDeterminismError (#2)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :approve
      def run
        wait_for(:approve, timeout: 60)
      rescue Mankai::Workflows::CancelledError
        shielded { activity!("activities.cleanup") }
        raise
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"w" => wf})
    env.stub_activity("activities.cleanup", "cleaned")
    env.start("w", id: "tw-cancel-1").value!
    env.cancel("tw-cancel-1", reason: "abort").value!

    desc = env.describe("tw-cancel-1").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::CANCELLED)
    expect(env.history("tw-cancel-1").value!).to be_replayable_by(wf)
  end

  it "replays cleanly after a signal/timer race followed by another activity (#3)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :go
      def run
        sig = wait_for(:go, timeout: 10)
        res = activity!("activities.after", got: sig ? sig.data : "timeout")
        {"res" => res}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"race" => wf})
    env.stub_activity("activities.after") { |got:| "ok:#{got}" }
    handle = env.start("race", id: "race-1").value!

    # Record SignalReceived before TimerFired without draining between them
    env.client.signal("race-1", :go, "hello").value!
    env.store.fire_timer(run_id: handle.run_id, seq: 2)
    env.store.append_events(
      handle.run_id,
      [{type: Mankai::Workflows::Engine::Events::TIMER_FIRED, data: {"scheduled_seq" => 2}, recorded_at: env.now + 10}]
    )
    env.drain!

    desc = env.describe("race-1").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.result).to eq({"res" => "ok:hello"})
    expect(env.history("race-1").value!).to be_replayable_by(wf)
  end

  it "keeps deterministic now/ulid identical between first run and replay across side_effect and wait_for (#4)" do
    seen_timestamps = []
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :ping
      define_method(:run) do
        side_effect { "val" }
        t1 = now.iso8601(6)
        wait_for(:ping)
        t2 = now.iso8601(6)
        activity!("activities.record", t1: t1, t2: t2)
        seen_timestamps << [t1, t2]
        {"t1" => t1, "t2" => t2}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"det" => wf})
    env.stub_activity("activities.record", "ok")
    env.start("det", id: "det-1").value!
    env.advance_time(5)
    env.signal("det-1", :ping, {}).value!

    expect(env.describe("det-1").value!.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(env.history("det-1").value!).to be_replayable_by(wf)
  end

  it "fences running activities during shielded cancel cleanup and ignores duplicate cancel (#5)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.slow")
      rescue Mankai::Workflows::CancelledError
        shielded { activity!("activities.cleanup") }
        raise
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"sh" => wf})
    env.stub_activity("activities.slow", "slow_done")
    env.stub_activity("activities.cleanup", "clean_done")

    h = env.client.start("sh", id: "sh-1").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)
    # Claim attempt 1 so it is "running"
    env.store.claim_activity_attempt(run_id: h.run_id, seq: 2, attempt: 1, started_at: env.now)

    # First cancel + workflow task cancels running slow activity and schedules shielded cleanup
    env.client.cancel("sh-1", reason: "stop").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)

    # Duplicate cancel must NOT cancel the queued shielded cleanup activity
    env.client.cancel("sh-1", reason: "stop again").value!
    # Late result from slow activity must be ignored
    env.store.complete_activity_attempt(run_id: h.run_id, seq: 2, attempt: 1, closed_at: env.now)

    env.drain!
    desc = env.describe("sh-1").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::CANCELLED)
    expect(env.history("sh-1").value!).to be_replayable_by(wf)
  end

  it "detects removed trailing commands in Replay as NonDeterminismError (#6)" do
    wf_v1 = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.a")
        activity!("activities.b")
        "done"
      end
    end
    wf_v2 = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.a")
        "done"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"ver" => wf_v1})
    env.stub_activity("activities.a", 1)
    env.stub_activity("activities.b", 2)
    env.start("ver", id: "ver-1").value!

    result = Mankai::Workflows::Testing.replay(env.history("ver-1").value!, wf_v2)
    expect(result).to be_failure
    expect(result.failure).to include("Non-determinism")
  end

  it "rolls back transactional activity writes when the attempt fence is stale (#7)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.tx")
      end
    end

    side_write_rolled_back = false
    env = nil
    tx_act = Class.new(Mankai::Workflows::Activity) do
      config.transactional = true
      define_method(:call) do
        env.store.append_events(env.describe("tx-1").value!.run_id,
          [{type: "SideEffectRecorded", data: {"value" => "temp"}, recorded_at: env.now}])
        # Simulate attempt being timed out mid-execution before commit
        env.store.fail_activity_attempt(
          run_id: env.describe("tx-1").value!.run_id, seq: 2, attempt: 1,
          status: "timed_out", closed_at: env.now, last_error: nil
        )
        side_write_rolled_back = true
        "ok"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"tx" => wf},
      activities: {"activities.tx" => tx_act}
    )
    h = env.client.start("tx", id: "tx-1").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)
    events_before = env.store.load_events(h.run_id).length

    res = env.executor.execute_activity_attempt(
      workflow_id: h.workflow_id, run_id: h.run_id, seq: 2, attempt: 1, input: {}
    )
    expect(res).to eq(Dry::Monads::Success(:stale))
    expect(side_write_rolled_back).to be(true)
    expect(env.store.load_events(h.run_id).length).to eq(events_before)
  end

  it "propagates engine/store errors instead of turning them into activity failures (#8)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.ok")
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"eng" => wf})
    env.stub_activity("activities.ok", "good")
    h = env.client.start("eng", id: "eng-1").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)

    allow(env.store).to receive(:complete_activity_attempt).and_raise(IOError, "db blip")
    expect {
      env.executor.execute_activity_attempt(
        workflow_id: h.workflow_id, run_id: h.run_id, seq: 2, attempt: 1, input: {}
      )
    }.to raise_error(IOError, "db blip")
  end

  it "does not reschedule activity retries on a terminated workflow run (#9)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.flaky", retry_policy: {max_attempts: 3, backoff: :constant, delay: 5})
      end
    end

    env = nil
    flaky = Class.new(Mankai::Workflows::Activity) do
      define_method(:call) do
        env.client.terminate("term-retry-1", reason: "killed while running").value!
        raise "transient error"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"f" => wf},
      activities: {"activities.flaky" => flaky}
    )
    h = env.client.start("f", id: "term-retry-1").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)
    res = env.executor.execute_activity_attempt(
      workflow_id: h.workflow_id, run_id: h.run_id, seq: 2, attempt: 1, input: {}
    )
    expect(res).to eq(Dry::Monads::Success(:stale))
    expect(env.store.find_activity(run_id: h.run_id, seq: 2).attempt).to eq(1)
  end

  it "qualifies unqualified slice workflow types on registration, start, and list (#10)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        "charged"
      end
    end

    app = Class.new(Dry::System::Container)
    app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
      configure do |config|
        config.backend = :memory
        config.library_jobs = Mankai::Workflows::LIBRARY_JOBS
      end
    end
    app.start(:queue)

    slice = Class.new(Dry::System::Container)
    slice.define_singleton_method(:slice_name) { :billing }
    slice.register("workflows.charge", wf.new)
    slice.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
      configure do |config|
        config.backend = app["queue.backend"]
        config.library_jobs = Mankai::Workflows::LIBRARY_JOBS
      end
    end
    slice.register_provider(:workflows, from: :mankai_workflows, source: :workflows) do
      configure do |config|
        config.workflows = {"charge" => "workflows.charge"}
        config.app_container = app
      end
    end
    slice.start(:queue)
    slice.start(:workflows)

    handle = slice["workflows"].start("charge", id: "b-1").value!
    expect(handle.type).to eq("billing:charge")
    expect(slice["workflows"].list(type: "charge").value!.items.map(&:workflow_id)).to eq(["b-1"])
  end

  it "validates ProviderSource retention, guard_calls, clock, keys, and exact LIBRARY_JOBS mapping (#11)" do
    wf = Class.new(Mankai::Workflows::Workflow) { def run = "ok" }

    build = lambda do |library_jobs: Mankai::Workflows::LIBRARY_JOBS, &blk|
      c = Class.new(Dry::System::Container)
      c.register("workflows.ok", wf.new)
      c.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure do |cfg|
          cfg.backend = :memory
          cfg.library_jobs = library_jobs
        end
      end
      c.register_provider(:workflows, from: :mankai_workflows, source: :workflows) do
        configure do |cfg|
          cfg.workflows = {"ok" => "workflows.ok"}
          blk&.call(cfg)
        end
      end
      c.start(:queue)
      c
    end

    expect { build.call { |c| c.retention = Object.new }.start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /retention/)
    expect { build.call { |c| c.retention = nil }.start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /retention/)
    expect { build.call { |c| c.guard_calls = "yes" }.start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /guard_calls/)
    expect { build.call { |c| c.clock = 123 }.start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /clock/)
    expect { build.call { |c| c.logger_key = "" }.start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /logger_key/)

    wrong_map = Mankai::Workflows::LIBRARY_JOBS.merge("mankai.workflows.task" => "wrong.key")
    expect { build.call(library_jobs: wrong_map).start(:workflows) }
      .to raise_error(Mankai::Workflows::ConfigurationError, /mankai\.workflows\.task/)
  end

  it "validates explicit input: nil on Client#retry instead of reusing prior input (#12)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run(n: 1) = {"n" => n}
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"r" => wf})
    env.start("r", id: "retry-nil-1", n: 42).value!
    res = env.client.retry("retry-nil-1", input: nil)
    expect(res).to be_failure
    expect(res.failure.first).to eq(:invalid_input)
  end

  it "preserves per-workflow task_priority on subsequent workflow tasks (#13)" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      config.task_priority = -25
      signal :go
      def run
        wait_for(:go)
        "done"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"prio" => wf})
    env.start("prio", id: "prio-1").value!
    env.signal("prio-1", :go, {}).value!

    task_priorities = env.enqueued_jobs
      .select { |j| j[:job_key] == "mankai.workflows.task" }
      .map { |j| j[:priority] }
    expect(task_priorities).to eq([-25, -25])
  end

  it "publishes non_determinism notification outside store lock and transaction (#14)" do
    bus = Dry::Monitor::Notifications.new(:nd_lock_reg)
    wf_v1 = Class.new(Mankai::Workflows::Workflow) do
      def run = activity!("activities.a")
    end
    wf_v2 = Class.new(Mankai::Workflows::Workflow) do
      def run = activity!("activities.b")
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"nd" => wf_v1}, notifications: bus)
    env.stub_activity("activities.a", 1)
    env.stub_activity("activities.b", 2)
    h = env.client.start("nd", id: "nd-1").value!
    env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)

    lock_held_in_cb = nil
    mutex = env.store.instance_variable_get(:@mutex)
    bus.subscribe(:"mankai.workflows.non_determinism") do |_evt|
      lock_held_in_cb = mutex.owned? || !env.store.send(:current_tx).nil?
    end

    # Swap workflow class to trigger non-determinism
    wf_key = env.instance_variable_get(:@registry).workflows["nd"]
    env.instance_variable_get(:@container)[wf_key] = wf_v2.new
    expect {
      env.executor.run_workflow_task(workflow_id: h.workflow_id, run_id: h.run_id)
    }.to raise_error(Mankai::Workflows::NonDeterminismError)
    expect(lock_held_in_cb).to be(false)
  end

  it "enforces Activity.input_schema and passes Mankai::Jobs::TimeLimit from Activity.config.timeout (#15)" do
    seen_limit = nil
    strict_act = Class.new(Mankai::Workflows::Activity) do
      config.timeout = 12
      input_schema do
        required(:count).filled(:integer, gt?: 0)
      end

      define_method(:call) do |count:, time_limit: nil|
        seen_limit = time_limit
        count * 2
      end
    end

    wf = Class.new(Mankai::Workflows::Workflow) do
      def run(count:)
        activity!("activities.strict", count: count)
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"s" => wf},
      activities: {"activities.strict" => strict_act}
    )

    env.start("s", id: "s-ok", count: 3).value!
    expect(env.describe("s-ok").value!.result).to eq(6)
    expect(seen_limit).to be_a(Mankai::Jobs::TimeLimit)
    expect(seen_limit.seconds).to eq(12)
    expect(seen_limit.expires_at).not_to be_nil

    # Also verify unbounded Mankai::Jobs::TimeLimit.new(nil) (as passed by mankai-jobs ActivityTask)
    seen_limit = nil
    h2 = env.client.start("s", id: "s-unbounded", count: 4).value!
    env.executor.run_workflow_task(workflow_id: h2.workflow_id, run_id: h2.run_id)
    env.executor.execute_activity_attempt(
      workflow_id: h2.workflow_id, run_id: h2.run_id, seq: 2, attempt: 1,
      input: {"count" => 4}, time_limit: Mankai::Jobs::TimeLimit.new(nil)
    )
    expect(seen_limit).to be_a(Mankai::Jobs::TimeLimit)
    expect(seen_limit.seconds).to eq(12)
    expect(seen_limit.expires_at).not_to be_nil

    env.start("s", id: "s-bad", count: -5).value!
    bad_desc = env.describe("s-bad").value!
    expect(bad_desc.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(bad_desc.error.type).to eq("validation")
  end

  it "handles 80-bit random overflow in monotonic ID generation without corrupting timestamp (#16)" do
    ids = Mankai::Workflows::IDs.new
    t = Time.utc(2026, 9, 1, 0, 0, 0)
    first = ids.generate_run_id(time: t)
    ids.instance_variable_set(:@last_run_random, Mankai::ID::ULID::MAX_RANDOM)
    second = ids.generate_run_id(time: t)

    expect(second).to be > first
    expect(ids.validate_run_id(second)).to be_success
  end
end
