# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe "Workflow lifecycle: conflict/reuse, cancel/shielded, terminate, timeouts, history limits, cleanup" do
  it "supports id_conflict, id_reuse, and transaction rollback on start" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :finish
      def run(fail_it: false)
        wait_for(:finish)
        fail_workflow("boom", status: 502) if fail_it
        "done"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"life" => wf})

    env.store.transaction do
      env.client.start("life", id: "rolled-back").value!
      raise Mankai::Workflows::Store::Rollback
    end
    expect(env.describe("rolled-back")).to eq(Dry::Monads::Failure(:not_found))

    h1 = env.start("life", id: "order-7").value!
    expect(env.start("life", id: "order-7", id_conflict: :fail)).to eq(
      Dry::Monads::Failure[:already_started, h1.run_id]
    )
    h_existing = env.start("life", id: "order-7", id_conflict: :use_existing).value!
    expect(h_existing.run_id).to eq(h1.run_id)

    env.signal("order-7", :finish).value!
    expect(env.start("life", id: "order-7", id_reuse: :reject)).to eq(Dry::Monads::Failure(:id_reuse_rejected))
    expect(env.start("life", id: "order-7", id_reuse: :allow_if_faulted)).to eq(
      Dry::Monads::Failure(:id_reuse_rejected)
    )

    env.start("life", id: "order-7", id_reuse: :allow, fail_it: true).value!
    env.signal("order-7", :finish).value!
    expect(env.describe("order-7").value!.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(env.describe("order-7").value!.error.type).to eq("boom")
    expect(env.describe("order-7").value!.error.status).to eq(502)

    expect(env.start("life", id: "order-7", id_reuse: :allow_if_faulted)).to be_success
  end

  it "faults with runtime 500 on unhandled exceptions and timed_out 408 on execution_timeout" do
    boom_wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        raise ArgumentError, "invalid state"
      end
    end
    slow_wf = Class.new(Mankai::Workflows::Workflow) do
      config.execution_timeout = 30
      def run
        self.sleep(3600)
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"boom" => boom_wf, "slow" => slow_wf})
    env.start("boom", id: "boom-1").value!
    boom_desc = env.describe("boom-1").value!
    expect(boom_desc.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(boom_desc.close_reason).to eq("faulted")
    expect(boom_desc.error.type).to eq("runtime")
    expect(boom_desc.error.status).to eq(500)
    expect(boom_desc.error.details["exception"]).to eq("ArgumentError")

    env.start("slow", id: "slow-1").value!
    env.advance_time(30)
    slow_desc = env.describe("slow-1").value!
    expect(slow_desc.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(slow_desc.close_reason).to eq("timed_out")
    expect(slow_desc.error.type).to eq("timeout")
    expect(slow_desc.error.status).to eq(408)
  end

  it "allows cleanup inside shielded on cancel, cancels unstarted activities, and terminates immediately" do
    refunded = []
    wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        self.sleep(3600)
      rescue Mankai::Workflows::CancelledError
        shielded { activity!("activities.refund") }
        raise
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"cancel" => wf})
    env.stub_activity("activities.refund") { refunded << :done; "refunded" }

    env.start("cancel", id: "c-1").value!
    env.cancel("c-1", reason: "user requested").value!

    desc = env.describe("c-1").value!
    expect(refunded).to eq([:done])
    expect(desc.status).to eq(Mankai::Workflows::Status::CANCELLED)
    expect(desc.close_reason).to eq("cancelled")
    expect(desc.error).to be_nil

    # Queued activity never runs when cancelled before starting
    ran = false
    pending_wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        activity!("activities.never")
      end
    end
    env2 = Mankai::Workflows::Testing::Environment.new(workflows: {"p" => pending_wf})
    env2.stub_activity("activities.never") { ran = true; "x" }
    h2 = env2.client.start("p", id: "p-1").value!
    env2.executor.run_workflow_task(workflow_id: h2.workflow_id, run_id: h2.run_id)
    env2.client.cancel("p-1").value!
    env2.drain!
    expect(ran).to be(false)
    expect(env2.describe("p-1").value!.status).to eq(Mankai::Workflows::Status::CANCELLED)

    # Terminate closes immediately without running cleanup
    refunded.clear
    env.start("cancel", id: "t-1").value!
    env.terminate("t-1", reason: "stuck").value!
    term_desc = env.describe("t-1").value!
    expect(refunded).to eq([])
    expect(term_desc.status).to eq(Mankai::Workflows::Status::CANCELLED)
    expect(term_desc.close_reason).to eq("terminated")
  end

  it "publishes history.large past warn threshold and faults with history_too_large past max threshold" do
    bus = Dry::Monitor::Notifications.new(:test)
    events_seen = []
    loop_wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        10.times { activity!("activities.tick") }
        "done"
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"loop" => loop_wf},
      notifications: bus,
      history_warn_events: 4,
      history_max_events: 8
    )
    env.stub_activity("activities.tick", "ok")
    bus.subscribe(:"mankai.workflows.history.large") { |evt| events_seen << evt.payload }

    env.start("loop", id: "loop-1").value!
    desc = env.describe("loop-1").value!
    expect(events_seen.length).to eq(1)
    expect(desc.status).to eq(Mankai::Workflows::Status::FAULTED)
    expect(desc.error.type).to eq("history_too_large")
    expect(desc.error.status).to eq(500)
  end

  it "deletes expired closed runs via Jobs::Cleanup without deleting open runs" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :done
      def run(close_now: false)
        return "ok" if close_now

        wait_for(:done)
      end
    end

    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"ret" => wf}, start_time: t0)
    env.start("ret", id: "old-closed", close_now: true).value!
    env.start("ret", id: "still-open", close_now: false).value!

    env.advance_time(31 * 86_400)
    cleanup = Mankai::Workflows::Jobs::Cleanup.new(store: env.store, clock: -> { env.now })
    expect(cleanup.call).to eq(Dry::Monads::Success(1))
    expect(env.describe("old-closed")).to eq(Dry::Monads::Failure(:not_found))
    expect(env.describe("still-open")).to be_success
  end
end
