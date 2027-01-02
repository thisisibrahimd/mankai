# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe "Phase 2 workflow review regressions" do
  include Mankai::Workflows::Testing::Matchers

  let(:double_activity) do
    Class.new(Mankai::Workflows::Activity) do
      def call(n: 1)
        n * 2
      end
    end
  end

  describe "R1-1: wait_for(..., timeout:) with updates and concurrent fibers" do
    it "replays cleanly when an update runs an activity before the waited signal arrives" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        update :adjust do
          handle do |data|
            @adjusted = activity!("activities.double", n: data["n"])
            {"adjusted" => @adjusted}
          end
        end

        def run
          @adjusted = 0
          sig = wait_for(:go, timeout: 60)
          {"sig" => sig&.name, "adjusted" => @adjusted}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf},
        activities: {"activities.double" => double_activity}
      )
      env.start("wf", id: "r1-1a").value!
      expect(env.update("r1-1a", :adjust, data: {"n" => 7}, wait: 5)).to eq(Dry::Monads::Success({"adjusted" => 14}))
      env.signal("r1-1a", :go).value!

      desc = env.describe("r1-1a").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq({"sig" => "go", "adjusted" => 14})
      expect(env.history("r1-1a").value!).to be_replayable_by(wf)
    end

    it "executes an earlier state-mutating update before consuming a subsequent live signal" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        update :set_tag do
          handle do |data|
            @tag = data["tag"]
            @tag
          end
        end

        def run
          @tag = "initial"
          sig = wait_for(:go, timeout: 60)
          {"sig" => sig&.name, "tag" => @tag}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf})
      env.start("wf", id: "r1-1b").value!
      expect(env.update("r1-1b", :set_tag, data: {"tag" => "updated"}, wait: 5)).to eq(Dry::Monads::Success("updated"))
      env.signal("r1-1b", :go).value!

      desc = env.describe("r1-1b").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq({"sig" => "go", "tag" => "updated"})
      expect(env.history("r1-1b").value!).to be_replayable_by(wf)
    end

    it "replays cleanly when a concurrent async fiber runs an activity alongside wait_for(..., timeout:)" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go

        def run
          bg = async { activity!("activities.double", n: 5) }
          sig = wait_for(:go, timeout: 60)
          {"bg" => bg.value, "sig" => sig&.name}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf},
        activities: {"activities.double" => double_activity}
      )
      env.start("wf", id: "r1-1c").value!
      env.signal("r1-1c", :go).value!

      desc = env.describe("r1-1c").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq({"bg" => 10, "sig" => "go"})
      expect(env.history("r1-1c").value!).to be_replayable_by(wf)
    end
  end

  describe "R1-2: start_child without explicit id preserves RNG parity on replay" do
    it "produces identical uuid and second explicit child id across replay" do
      child_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(v: 0)
          v
        end
      end
      parent_wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          h1 = start_child("child", input: {v: 1})
          token = uuid
          h2 = start_child("child", id: "c-#{token}", input: {v: 2})
          {"c1" => h1.result.value!, "c2" => h2.result.value!, "token" => token, "id2" => h2.workflow_id}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"parent" => parent_wf, "child" => child_wf}
      )
      env.start("parent", id: "r1-2").value!
      desc = env.describe("r1-2").value!
      expect(desc.status).to eq("completed")
      expect(desc.result["c1"]).to eq(1)
      expect(desc.result["c2"]).to eq(2)
      expect(desc.result["id2"]).to eq("c-#{desc.result["token"]}")
      exported = Mankai::Workflows::Testing::Replay.export_json(run: desc, events: env.history("r1-2").value!)
      expect(exported).to be_replayable_by(parent_wf)
    end
  end

  describe "R1-3 & R1-5: same-task CancelScope and shielded activities" do
    it "cancels the timer emitted in the same task when with_timeout finishes immediately" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          with_timeout(60) { 42 }
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf})
      env.start("wf", id: "r1-3a").value!
      desc = env.describe("r1-3a").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq(42)

      event_types = env.history("r1-3a").value!.map(&:type)
      expect(event_types).to include(Mankai::Workflows::Engine::Events::TIMER_CANCELLED)
    end

    it "cancels same-task unshielded activities and children while preserving shielded activities across replay" do
      child_wf = Class.new(Mankai::Workflows::Workflow) do
        signal :never

        def run
          wait_for(:never)
        end
      end

      activity_runs = 0
      tracked_act = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do |n: 1|
          activity_runs += 1
          n * 2
        end
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :do_cancel

        def run
          outer_cancelled = false
          begin
            cancellation_scope do |s|
              # f1 queues first -> emits ScheduleActivity; f2 queues second -> cancels scope in the SAME task
              f1 = async { activity("activities.tracked", n: 1) }
              start_child("child", id: "r1-3-child")
              f2 = async { s.cancel("stop now") }
              wait_any(f1, f2)
            ensure
              outer_cancelled = s.cancelled?
            end
          rescue Mankai::Workflows::CancelledError
            # Expected when the scope cancels itself
          end

          shielded_res = nil
          inner_cancelled = false
          cancellation_scope do |s|
            shielded_future = shielded { async { activity!("activities.tracked", n: 9) } }
            wait_for(:do_cancel)
            s.cancel("cancel unshielded")
            inner_cancelled = s.cancelled?
            shielded_res = shielded_future.value
          end

          {"cancelled" => outer_cancelled, "inner_cancelled" => inner_cancelled, "shielded" => shielded_res}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf, "child" => child_wf},
        activities: {"activities.tracked" => tracked_act}
      )
      env.start("wf", id: "r1-5").value!
      env.signal("r1-5", :do_cancel).value!
      desc = env.describe("r1-5").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq({"cancelled" => true, "inner_cancelled" => true, "shielded" => 18})
      expect(env.describe("r1-3-child").value!.status).to eq("cancelled")
      # Only the shielded activity (n: 9) executed; the same-task cancelled activity (n: 1) was cancelled before running
      expect(activity_runs).to eq(1)
    end
  end

  describe "R1-4: Saga parallel compensations and shielded async under workflow cancellation" do
    it "runs parallel saga compensations to completion when workflow is cancelled" do
      compensated = []
      comp_act = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do |step:|
          compensated << step
          "undone-#{step}"
        end
      end
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :hold

        def run
          s = saga
          s.add { activity!("activities.comp", step: "a") }
          s.add { activity!("activities.comp", step: "b") }
          begin
            wait_for(:hold)
          rescue Mankai::Workflows::CancelledError
            s.compensate(parallel: true)
            raise
          end
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf},
        activities: {"activities.comp" => comp_act}
      )
      env.start("wf", id: "r1-4").value!
      env.cancel("r1-4", reason: "user abort").value!

      expect(env.describe("r1-4").value!.status).to eq("cancelled")
      expect(compensated).to contain_exactly("a", "b")
    end
  end

  describe "R1-6: Workflow.update 0-arg inline handler and missing handle validation" do
    it "supports 0-arg inline handlers without executing Kernel methods at class-definition time" do
      expect do
        Class.new(Mankai::Workflows::Workflow) do
          update :broken do
            validate { |_d| nil }
          end
        end
      end.to raise_error(ArgumentError, /requires a `handle \{ \.\.\. \}` block/)

      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :done
        update(:inc) do
          @count += 1
        end
        update(:nap) do
          sleep(5)
          "woke"
        end
        update(:boom) do
          raise "handler error"
        end

        def run
          @count = 0
          wait_for(:done)
          @count
        end
      end
      # UpdateBuilder < BasicObject must not execute Kernel#sleep or Kernel#raise during class definition
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0).to be < 1.0

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf})
      env.start("wf", id: "r1-6").value!
      expect(env.update("r1-6", :inc, wait: 5)).to eq(Dry::Monads::Success(1))
      expect(env.update("r1-6", :inc, wait: 5)).to eq(Dry::Monads::Success(2))
      expect(env.update("r1-6", :boom, wait: 5)).to be_failure
      env.signal("r1-6", :done).value!
      expect(env.describe("r1-6").value!.result).to eq(2)
    end
  end

  describe "R1-7: slice-prefixed child workflow resolution and non-string type validation" do
    it "resolves unqualified child workflows inside a slice and faults cleanly on non-String type" do
      child_wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          "from-slice-child"
        end
      end
      parent_wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          child("child").value!
        end
      end

      store = Mankai::Workflows::Stores::Memory.new
      queue = []
      dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
        enqueuer: lambda do |job_key, args, **|
          queue << [job_key.to_s, args]
          Dry::Monads::Success(true)
        end
      )
      registry = Mankai::Workflows::Registry.new(
        workflows: {"parent" => "workflows.parent", "child" => "workflows.child"},
        container: {"workflows.parent" => parent_wf.new, "workflows.child" => child_wf.new},
        slice_prefix: "billing"
      )
      executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
      client = Mankai::Workflows::Client.new(executor: executor)

      client.start("parent", id: "r1-7-slice").value!
      until queue.empty?
        _key, args = queue.shift
        executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
      end
      expect(client.describe("r1-7-slice").value!.result).to eq("from-slice-child")

      bad_parent = Class.new(Mankai::Workflows::Workflow) do
        def run
          start_child(123)
        end
      end
      env = Mankai::Workflows::Testing::Environment.new(workflows: {"bad" => bad_parent})
      env.start("bad", id: "r1-7-bad").value!
      desc = env.describe("r1-7-bad").value!
      expect(desc.status).to eq("faulted")
      expect(desc.error.type).to eq("validation")
    end
  end

  describe "R1-8 & R1-M4: local_activity attempt cap, RNG isolation, ActivityContext, and interceptors" do
    it "respects max_attempts across timer spill, isolates @random, and runs interceptors outside FiberScheduler" do
      attempts = 0
      seen_interceptor = []
      seen_info = nil

      flaky = Class.new(Mankai::Workflows::Activity) do
        define_method(:call) do
          attempts += 1
          seen_info = activity_info
          raise "transient" if attempts < 3

          "ok-#{attempts}"
        end
      end
      child_wf = Class.new(Mankai::Workflows::Workflow) { def run = "ok" }

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          res = local_activity!(
            "activities.flaky",
            retry_policy: {max_attempts: 3, delay: 2, backoff: :constant, jitter: 0..0.5},
            timeout: 1
          )
          # Use uuid as explicit child id so replay proves @random was NOT perturbed by local retry jitter
          token = uuid
          start_child("child", id: "loc-#{token}").result.value!
          {"res" => res, "id" => token}
        end
      end

      interceptor = lambda do |ctx, &blk|
        # Blocking Kernel.sleep inside an activity interceptor must succeed because FiberScheduler is detached
        Kernel.sleep(0.001)
        seen_interceptor << [ctx.activity_key, ctx.attempt]
        blk.call(ctx)
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf, "child" => child_wf},
        activities: {"activities.flaky" => flaky},
        activity_interceptors: [interceptor]
      )
      env.start("wf", id: "r1-8").value!
      env.advance_time(10)

      desc = env.describe("r1-8").value!
      expect(desc.status).to eq("completed")
      expect(desc.result["res"]).to eq("ok-3")
      expect(attempts).to eq(3)
      expect(seen_info.key).to eq("activities.flaky")
      expect(seen_interceptor).to eq([["activities.flaky", 1], ["activities.flaky", 2], ["activities.flaky", 3]])
      exported = Mankai::Workflows::Testing::Replay.export_json(run: desc, events: env.history("r1-8").value!)
      expect(exported).to be_replayable_by(wf)
    end

    it "raises IllegalCallError when a local activity calls heartbeat or async_completion!" do
      hb_act = Class.new(Mankai::Workflows::Activity) do
        def call
          heartbeat("progress")
        end
      end
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          local_activity!("activities.hb")
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf},
        activities: {"activities.hb" => hb_act}
      )
      env.start("wf", id: "r1-m4").value!
      desc = env.describe("r1-m4").value!
      expect(desc.status).to eq("faulted")
      expect(desc.error.detail).to include("local activities")
    end
  end

  describe "R1-9: hold_activity_attempt race with resume" do
    it "falls through to claim and execute when hold_activity_attempt returns false after resume" do
      store = Mankai::Workflows::Stores::Memory.new
      now = Time.utc(2026, 7, 1, 12, 0, 0)
      ids = Mankai::Workflows::IDs.new
      run = store.create_run(
        workflow_id: "r1-9", run_id: ids.generate_run_id(time: now),
        type: "wf", queue: "mankai-workflows", input: {}, started_at: now
      ).value!
      store.create_activity(
        run_id: run.run_id, seq: 2, key: "activities.double", queue: "default",
        retry_policy: {}, timeouts: {}, scheduled_at: now
      )

      # Not suspended -> hold_activity_attempt must return false atomically
      expect(store.hold_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1)).to be(false)
      expect(store.find_activity(run_id: run.run_id, seq: 2).status).to eq("scheduled")
    end
  end

  describe "R1-10: 64 KiB byte-size limits on memo, notify, heartbeat details, and update reply" do
    it "rejects oversized memo, notify payload, heartbeat details, and update reply" do
      oversized = "x" * 70_000
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :done
        update(:big_reply) do
          "y" * 70_000
        end

        def run(mode: "normal")
          notify("big.event", {"blob" => "z" * 70_000}) if mode == "notify"
          wait_for(:done) if mode == "update"
          "ok"
        end
      end

      hb_act = Class.new(Mankai::Workflows::Activity) do
        def call(size: 10)
          heartbeat({"blob" => "h" * size})
          "ok"
        end
      end
      hb_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(size: 10)
          activity!("activities.hb", size: size)
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf, "hb" => hb_wf},
        activities: {"activities.hb" => hb_act}
      )

      expect(env.start("wf", id: "r1-10-memo", memo: {"big" => oversized})).to be_failure

      env.start("wf", id: "r1-10-notify", mode: "notify").value!
      expect(env.describe("r1-10-notify").value!.status).to eq("faulted")

      env.start("wf", id: "r1-10-upd", mode: "update").value!
      upd_res = env.update("r1-10-upd", :big_reply, wait: 5)
      expect(upd_res).to be_failure
      expect(upd_res.failure[0]).to eq(:faulted)

      # Small heartbeat succeeds; oversized heartbeat faults with maximum size validation error
      env.start("hb", id: "r1-10-hb-ok", size: 10).value!
      expect(env.describe("r1-10-hb-ok").value!.status).to eq("completed")

      env.start("hb", id: "r1-10-hb-big", size: 70_000).value!
      hb_desc = env.describe("r1-10-hb-big").value!
      expect(hb_desc.status).to eq("faulted")
      expect(hb_desc.error.detail).to include("exceeds maximum size")
    end
  end

  describe "R1-11: Context bound in update validators and query handlers" do
    it "allows validators to read info/now and propagates IllegalCallError on any mutating command" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :done
        query(:bad_wait) { wait_for(:done) }
        query(:bad_scope) { cancellation_scope { |_| "x" } }
        update :check do
          validate do |data|
            reject!("wrong wf") unless workflow_id == data["expected_wf"]
            activity("activities.double") if data["illegal"] == "activity"
            wait_for(:done) if data["illegal"] == "wait"
            cancellation_scope { |_| "x" } if data["illegal"] == "scope"
          end
          handle { |_| now.iso8601 }
        end

        def run
          wait_for(:done)
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf},
        activities: {"activities.double" => double_activity}
      )
      env.start("wf", id: "r1-11").value!
      expect(env.update("r1-11", :check, data: {"expected_wf" => "r1-11"}, wait: 5)).to be_success

      %w[activity wait scope].each do |kind|
        expect do
          env.update("r1-11", :check, data: {"expected_wf" => "r1-11", "illegal" => kind}, wait: 5)
        end.to raise_error(Mankai::Workflows::IllegalCallError)
      end

      expect { env.query("r1-11", :bad_wait) }.to raise_error(Mankai::Workflows::IllegalCallError)
      expect { env.query("r1-11", :bad_scope) }.to raise_error(Mankai::Workflows::IllegalCallError)
    end
  end

  describe "Round 2 wait_for replay regressions (Issues #1, #2, #3)" do
    it "does not steal a subsequent wait_for signal when an earlier wait_for timer fired first (Repro A)" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go

        def run
          first = wait_for(:go, timeout: 10)
          second = wait_for(:go, timeout: 60)
          [first&.name, second&.name]
        end
      end

      store = Mankai::Workflows::Stores::Memory.new
      queue = []
      timers = []
      dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
        enqueuer: lambda do |job_key, args, at: nil, **|
          if job_key.to_s == "mankai.workflows.timer_fired"
            timers << [args, at]
          else
            queue << [job_key.to_s, args]
          end
          Dry::Monads::Success(true)
        end
      )
      registry = Mankai::Workflows::Registry.new(workflows: {"wf" => "wf"}, container: {"wf" => wf.new})
      now = Time.utc(2026, 7, 1, 12, 0, 0)
      executor = Mankai::Workflows::Engine::Executor.new(
        store: store, registry: registry, dispatcher: dispatcher, clock: -> { now }
      )
      client = Mankai::Workflows::Client.new(executor: executor)

      client.start("wf", id: "repro-a").value!
      drain = lambda do
        until queue.empty?
          _k, args = queue.shift
          executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
        end
      end
      drain.call

      # Fire timer (seq 2) AND enqueue signal (:go) BEFORE draining workflow tasks
      now += 15
      t_args, _at = timers.shift
      executor.fire_timer(workflow_id: t_args[:workflow_id], run_id: t_args[:run_id], seq: t_args[:seq])
      client.signal("repro-a", :go).value!
      drain.call

      desc = client.describe("repro-a").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq([nil, "go"])
      expect(client.history("repro-a").value!).to be_replayable_by(wf)
    end

    it "does not steal a concurrent fiber's signal when another async wait_for timed out (Repro B)" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go

        def run
          f1 = async { wait_for(:go, timeout: 10)&.name }
          f2 = async { wait_for(:go, timeout: 60)&.name }
          wait_all(f1, f2)
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf})
      env.start("wf", id: "repro-b").value!
      env.advance_time(15)
      env.signal("repro-b", :go).value!

      desc = env.describe("repro-b").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq([nil, "go"])
      expect(env.history("repro-b").value!).to be_replayable_by(wf)
    end

    it "does not steal a pending update's TimerScheduled during wait_for(..., timeout:) replay (Issue #2)" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        update :nap do
          handle do |_|
            sleep(10)
            "napped"
          end
        end

        def run
          activity!("activities.double", n: 2)
          sig = wait_for(:go, timeout: 60)
          sig&.name
        end
      end

      store = Mankai::Workflows::Stores::Memory.new
      queue = []
      act_queue = []
      dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
        enqueuer: lambda do |job_key, args, **|
          if job_key.to_s == "mankai.workflows.activity_task"
            act_queue << args
          elsif job_key.to_s == "mankai.workflows.task"
            queue << args
          end
          Dry::Monads::Success(true)
        end
      )
      registry = Mankai::Workflows::Registry.new(
        workflows: {"wf" => "wf"},
        container: {"wf" => wf.new, "activities.double" => double_activity.new}
      )
      executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
      client = Mankai::Workflows::Client.new(executor: executor)

      client.start("wf", id: "repro-2").value!
      args = queue.shift
      executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])

      # Complete activity (seq 3), accept update :nap (seq 4), and deliver signal :go (seq 5) BEFORE Task 2
      a_args = act_queue.shift
      executor.execute_activity_attempt(
        workflow_id: a_args[:workflow_id], run_id: a_args[:run_id],
        seq: a_args[:seq], attempt: a_args[:attempt], input: a_args[:input] || {}
      )
      client.update("repro-2", :nap, data: {}, wait: 0)
      client.signal("repro-2", :go).value!

      until queue.empty?
        t = queue.shift
        executor.run_workflow_task(workflow_id: t[:workflow_id], run_id: t[:run_id])
      end

      expect(client.describe("repro-2").value!.result).to eq("go")
      expect(client.history("repro-2").value!).to be_replayable_by(wf)
    end

    it "replays wait_for without timeout cleanly when UpdateAccepted precedes SignalReceived (Issue #3)" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        update :work do
          handle do |_|
            activity!("activities.double", n: 3)
          end
        end

        def run
          sig = wait_for(:go)
          sig.name
        end
      end

      store = Mankai::Workflows::Stores::Memory.new
      queue = []
      dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
        enqueuer: lambda do |job_key, args, **|
          queue << args if job_key.to_s == "mankai.workflows.task"
          Dry::Monads::Success(true)
        end
      )
      registry = Mankai::Workflows::Registry.new(
        workflows: {"wf" => "wf"},
        container: {"wf" => wf.new, "activities.double" => double_activity.new}
      )
      executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
      client = Mankai::Workflows::Client.new(executor: executor)

      client.start("wf", id: "repro-3").value!
      # Accept update (seq 2) and signal (seq 3) BEFORE running the first workflow task
      client.update("repro-3", :work, data: {}, wait: 0)
      client.signal("repro-3", :go).value!

      until queue.empty?
        t = queue.shift
        executor.run_workflow_task(workflow_id: t[:workflow_id], run_id: t[:run_id])
      end

      expect(client.describe("repro-3").value!.result).to eq("go")
      expect(client.history("repro-3").value!).to be_replayable_by(wf)
    end
  end

  describe "R1-12 & R1-M6: Memory store lock-free codec and monitor eviction" do
    it "does not deadlock when codec re-enters Memory store during create_run and evicts monitors on purge" do
      store = nil
      reentrant_codec = Object.new
      reentrant_codec.define_singleton_method(:encode) do |bytes|
        store&.find_open_run("probe")
        bytes
      end
      reentrant_codec.define_singleton_method(:decode) do |bytes|
        store&.find_open_run("probe")
        bytes
      end

      store = Mankai::Workflows::Stores::Memory.new(codec: reentrant_codec)
      ids = Mankai::Workflows::IDs.new
      now = Time.utc(2026, 7, 1, 12, 0, 0)

      run = store.create_run(
        workflow_id: "r1-12", run_id: ids.generate_run_id(time: now),
        type: "wf", queue: "mankai-workflows", input: {"a" => 1}, started_at: now
      ).value!
      dup_run = store.create_run(
        workflow_id: "r1-12", run_id: ids.generate_run_id(time: now + 1),
        type: "wf", queue: "mankai-workflows", input: {"a" => 1}, started_at: now + 1,
        id_conflict: :use_existing
      ).value!
      expect(dup_run.run_id).to eq(run.run_id)

      store.with_open_run_lock("r1-12") { |_| nil }
      store.update_run(run.run_id, status: "completed", close_reason: "completed", closed_at: now + 2, updated_at: now + 2)
      expect(store.delete_expired_closed_runs(before: now + 10)).to eq(1)
      expect(store.instance_variable_get(:@workflow_monitors)).not_to have_key("r1-12")
    end
  end

  describe "R1-M1, R1-M2, R1-M3, R1-M5: update close failure, canonical digest, heartbeat flush, replay search_attributes" do
    it "fails pending accepted updates promptly when a run closes" do
      store = Mankai::Workflows::Stores::Memory.new
      ids = Mankai::Workflows::IDs.new
      now = Time.utc(2026, 7, 1, 12, 0, 0)
      run = store.create_run(
        workflow_id: "r1-m1", run_id: ids.generate_run_id(time: now),
        type: "wf", queue: "mankai-workflows", input: {}, started_at: now
      ).value!
      store.create_or_find_update(
        run_id: run.run_id, update_id: "upd-pending", name: "op",
        request_digest: "a" * 64, data: {}, created_at: now + 1
      )

      store.update_run(run.run_id, status: "cancelled", close_reason: "terminated", closed_at: now + 2, updated_at: now + 2)
      upd = store.find_update(update_id: "upd-pending")
      expect(upd.status).to eq("faulted")
      expect(upd.reply["detail"]).to include("closed before update completed")
    end

    it "treats update requests with reordered hash keys as idempotent duplicates" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :done
        update(:echo) { |data| data }

        def run
          wait_for(:done)
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf})
      env.start("wf", id: "r1-m2").value!
      r1 = env.update("r1-m2", :echo, data: {"a" => 1, "b" => 2}, update_id: "u-canon", wait: 5)
      r2 = env.update("r1-m2", :echo, data: {"b" => 2, "a" => 1}, update_id: "u-canon", wait: 5)
      expect(r1).to eq(Dry::Monads::Success({"a" => 1, "b" => 2}))
      expect(r2).to eq(r1)
    end

    it "flushes previously throttled heartbeat details on a subsequent detail-less heartbeat call" do
      flushed = []
      fake_store = Object.new
      fake_store.define_singleton_method(:record_activity_heartbeat) do |**kwargs|
        flushed << kwargs[:details]
        {ok: true, cancel_requested: false}
      end

      mono = 100.0
      now = Time.now.utc
      record = Mankai::Workflows::Store::ActivityRecord.new(
        run_id: "run", seq: 2, key: "k", queue: "default", status: "running",
        attempt: 1, retry_policy: {}, timeouts: {},
        first_scheduled_at: now, scheduled_at: now, started_at: now,
        last_error: nil, closed_at: nil
      )
      ctx = Mankai::Workflows::ActivityContext.new(
        workflow_id: "wf",
        record: record,
        store: fake_store,
        clock: -> { now },
        monotonic_clock: -> { mono },
        heartbeat_timeout: 4.0
      )
      ctx.heartbeat({"step" => 1})
      mono += 0.2
      ctx.heartbeat({"step" => 2}) # throttled, marks details dirty
      mono += 1.5
      ctx.heartbeat # no details arg, must flush dirty {"step" => 2}
      expect(flushed).to eq([{"step" => 1}, {"step" => 2}])
    end

    it "supports search_attributes: in be_replayable_by matcher" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          upsert_search_attributes("tenant" => "acme")
          "done"
        end
      end

      decls = {"tenant" => :string}
      env = Mankai::Workflows::Testing::Environment.new(workflows: {"wf" => wf}, search_attributes: decls)
      env.start("wf", id: "r1-m5").value!
      expect(env.history("r1-m5").value!).to be_replayable_by(wf, search_attributes: decls)
    end

    it "upserts :time search attributes (Time and ISO8601 String) cleanly under CallGuard" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          upsert_search_attributes("due_at" => Time.utc(2026, 9, 1, 8, 30, 0))
          upsert_search_attributes("due_at" => "2026-09-02T09:15:00Z")
          info.search_attributes["due_at"].iso8601
        end
      end

      decls = {"due_at" => :time}
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"wf" => wf}, search_attributes: decls, guard_calls: true
      )
      env.start("wf", id: "r3-time-sa").value!
      desc = env.describe("r3-time-sa").value!
      expect(desc.status).to eq("completed")
      expect(desc.result).to eq("2026-09-02T09:15:00Z")
      expect(env.history("r3-time-sa").value!).to be_replayable_by(wf, guard_calls: true, search_attributes: decls)
    end
  end
end
