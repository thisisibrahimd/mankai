# frozen_string_literal: true

require "spec_helper"
require "stringio"
require "dry/monitor"
require "mankai/workflows/testing"

RSpec.describe Mankai::Workflows do
  include Mankai::Workflows::Testing::Matchers
  describe "patched? and deprecate_patch" do
    it "replays pre-patch and post-patch fixtures cleanly and catches pre-patch histories after deprecate_patch" do
      wf_v1 = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity!("activities.old_step")
        end
      end

      wf_v2 = Class.new(Mankai::Workflows::Workflow) do
        def run
          if patched?("use-new-step")
            activity!("activities.new_step")
          else
            activity!("activities.old_step")
          end
        end
      end

      wf_v3 = Class.new(Mankai::Workflows::Workflow) do
        def run
          deprecate_patch("use-new-step")
          activity!("activities.new_step")
        end
      end

      # Generate pre-patch history fixture from v1
      env1 = Mankai::Workflows::Testing::Environment.new(workflows: {"ver" => wf_v1})
      env1.stub_activity("activities.old_step") { "from_v1" }
      env1.start("ver", id: "ver-old").value!
      old_history = env1.history("ver-old").value!

      # Generate post-patch history fixture from v2
      env2 = Mankai::Workflows::Testing::Environment.new(workflows: {"ver" => wf_v2})
      env2.stub_activity("activities.new_step") { "from_v2" }
      env2.start("ver", id: "ver-new").value!
      new_history = env2.history("ver-new").value!
      expect(env2.describe("ver-new").value!.result).to eq("from_v2")
      expect(new_history.any? { |e| e.type == Mankai::Workflows::Engine::Events::MARKER_RECORDED }).to be(true)

      # v2 replays BOTH old (pre-patch) and new (post-patch) histories cleanly!
      expect(old_history).to be_replayable_by(wf_v2)
      expect(new_history).to be_replayable_by(wf_v2)

      # v3 (deprecate_patch) replays post-patch history AND new runs cleanly,
      # and rejects old pre-patch history as non-deterministic!
      expect(new_history).to be_replayable_by(wf_v3)
      expect(Mankai::Workflows::Testing::Replay.call(old_history, wf_v3)).to be_failure

      env3 = Mankai::Workflows::Testing::Environment.new(workflows: {"ver" => wf_v3})
      env3.stub_activity("activities.new_step") { "from_v3" }
      env3.start("ver", id: "ver-v3").value!
      expect(env3.describe("ver-v3").value!.result).to eq("from_v3")
      expect(env3.history("ver-v3").value!).to be_replayable_by(wf_v3)
    end
  end

  describe "continue_as_new" do
    it "continues with fresh history, increments continuation_count, carries unconsumed signals, preserves memo/search, and flips suggestion flag" do
      suggested_values = []
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :tick

        define_method(:run) do |count: 0, collected: []|
          suggested_values << [count, info.continue_as_new_suggested]
          if count == 0
            activity!("activities.noop")
            continue_as_new(count: 1, collected: collected)
          end
          sig = wait_for(:tick)
          {"count" => count, "sig" => sig.data, "memo" => info.memo, "cont" => info.continuation_count}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"cont" => wf},
        continue_as_new_threshold: 2,
        search_attributes: {"tenant" => :string}
      )
      env.stub_activity("activities.noop") { "ok" }

      # Start without draining so we can send a signal before continue_as_new triggers
      handle1 = env.client.start("cont", id: "cont-1", memo: {"origin" => "cron"}, search_attributes: {"tenant" => "acme"}, count: 0).value!
      env.client.signal("cont-1", :tick, "carried_payload").value!
      env.drain!

      desc = env.describe("cont-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.run_id).not_to eq(handle1.run_id)
      expect(desc.continuation_count).to eq(1)
      expect(desc.memo).to eq({"origin" => "cron"})
      expect(desc.search_attributes).to eq({"tenant" => "acme"})
      expect(desc.result).to eq({
        "count" => 1,
        "sig" => "carried_payload",
        "memo" => {"origin" => "cron"},
        "cont" => 1
      })
      # Old run closed with continued_as_new
      old_run = env.store.find_run(handle1.run_id)
      expect(old_run.close_reason).to eq("continued_as_new")
      # Suggestion flag flipped true on run 0 once history crossed threshold (after noop scheduled+completed)
      expect(suggested_values.any? { |c, flag| c == 0 && flag == true }).to be(true)
    end

    it "enforces max_continuations and max_carried_signals caps" do
      loop_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(n: 0)
          continue_as_new(n: n + 1)
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"loop" => loop_wf}, max_continuations: 2)
      env.start("loop", id: "loop-1", n: 0).value!
      desc = env.describe("loop-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::FAULTED)
      expect(desc.error.detail).to include("max_continuations")

      carry_wf = Class.new(Mankai::Workflows::Workflow) do
        signal :msg
        def run
          continue_as_new
        end
      end

      env2 = Mankai::Workflows::Testing::Environment.new(workflows: {"carry" => carry_wf}, max_carried_signals: 1)
      env2.client.start("carry", id: "carry-1").value!
      env2.client.signal("carry-1", :msg, 1).value!
      env2.client.signal("carry-1", :msg, 2).value!
      env2.drain!
      desc2 = env2.describe("carry-1").value!
      expect(desc2.status).to eq(Mankai::Workflows::Status::FAULTED)
      expect(desc2.error.detail).to include("max_carried_signals")
    end
  end

  describe "Saga helper" do
    it "runs compensations in reverse order inside shielded, collects errors without skipping, and supports parallel: true" do
      log = []
      wf = Class.new(Mankai::Workflows::Workflow) do
        define_method(:run) do |parallel: false|
          s = saga
          s.add { activity!("activities.comp", step: "first") }
          s.add { raise "comp_2_boom" }
          s.add { activity!("activities.comp", step: "third") }
          res = s.compensate(parallel: parallel)
          errors = res.failure? ? res.failure : []
          {"errors" => errors.map(&:message)}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"saga" => wf})
      env.stub_activity("activities.comp") do |step:|
        log << step
        "undone:#{step}"
      end

      env.start("saga", id: "saga-seq", parallel: false).value!
      desc = env.describe("saga-seq").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(log).to eq(%w[third first])
      expect(desc.result).to eq({"errors" => ["comp_2_boom"]})
      expect(env.history("saga-seq").value!).to be_replayable_by(wf)

      log.clear
      env.start("saga", id: "saga-par", parallel: true).value!
      desc_par = env.describe("saga-par").value!
      expect(desc_par.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(log).to contain_exactly("first", "third")
      expect(desc_par.result).to eq({"errors" => ["comp_2_boom"]})
    end
  end

  describe "suspend and resume" do
    it "holds queued activities, lets running activities finish, buffers timers/signals, emits upfront notifications, and supports CLI" do
      bus = Dry::Monitor::Notifications.new(:test)
      received = []
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :wake
        def run
          a = activity!("activities.step_a")
          self.sleep(5)
          sig = wait_for(:wake)
          {"a" => a, "sig" => sig.data}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"susp" => wf}, notifications: bus)
      bus.subscribe(:"mankai.workflows.workflow.suspended") { |e| received << [:suspended, e[:workflow_id]] }
      bus.subscribe(:"mankai.workflows.workflow.resumed") { |e| received << [:resumed, e[:workflow_id]] }

      step_calls = 0
      env.stub_activity("activities.step_a") do
        step_calls += 1
        "done_a"
      end

      # Start workflow and run initial task so activity_a is queued (scheduled), then suspend BEFORE activity_a starts!
      handle = env.client.start("susp", id: "susp-1").value!
      env.executor.run_workflow_task(workflow_id: "susp-1", run_id: handle.run_id)
      expect(env.suspend("susp-1")).to be_success
      expect(env.describe("susp-1").value!.status).to eq(Mankai::Workflows::Status::SUSPENDED)

      # Draining while suspended holds queued activity_a without executing it
      env.drain!
      expect(step_calls).to eq(0)
      expect(env.store.find_activity(run_id: handle.run_id, seq: 2).status).to eq("held")

      # Signal delivered while suspended is recorded but workflow does not advance
      env.signal("susp-1", :wake, "hello").value!
      expect(step_calls).to eq(0)
      expect(env.describe("susp-1").value!.status).to eq(Mankai::Workflows::Status::SUSPENDED)

      # Resume releases held activity_a and advances workflow to sleep(5)
      expect(env.resume("susp-1")).to be_success
      expect(step_calls).to eq(1)
      expect(env.describe("susp-1").value!.status).to eq(Mankai::Workflows::Status::WAITING)

      # Suspend again before timer fires, advance past timer -> TimerFired recorded, workflow stays suspended
      expect(env.suspend("susp-1")).to be_success
      env.advance_time(6)
      expect(env.describe("susp-1").value!.status).to eq(Mankai::Workflows::Status::SUSPENDED)

      # Resume -> workflow processes timer + buffered signal and completes!
      expect(env.resume("susp-1")).to be_success
      desc = env.describe("susp-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"a" => "done_a", "sig" => "hello"})

      # Upfront-registered notifications fired
      expect(received).to eq([
        [:suspended, "susp-1"],
        [:resumed, "susp-1"],
        [:suspended, "susp-1"],
        [:resumed, "susp-1"]
      ])

      # Suspending or resuming a closed run returns Failure(:closed)
      expect(env.suspend("susp-1")).to eq(Dry::Monads::Failure(:closed))
      expect(env.resume("susp-1")).to eq(Dry::Monads::Failure(:closed))

      # CLI Suspend and Resume commands
      if defined?(Mankai::Workflows::CLI::Suspend)
        env.client.start("susp", id: "susp-cli").value!
        fake_app = Struct.new(:client) do
          def start(_); end
          def [](_) = client
        end.new(env.client)

        s_out = StringIO.new
        Mankai::Workflows::CLI::Suspend.new(out: s_out, app: fake_app).call(workflow_id: "susp-cli")
        expect(s_out.string).to include("Suspended susp-cli")

        r_out = StringIO.new
        Mankai::Workflows::CLI::Resume.new(out: r_out, app: fake_app).call(workflow_id: "susp-cli")
        expect(r_out.string).to include("Resumed susp-cli")
      end
    end
  end
end
