# frozen_string_literal: true

require "dry/monitor"
require "logger"
require "stringio"
require "mankai/workflows/testing"

RSpec.describe "Client, Handle, Notifications, Logging, and Testing kit" do
  include Mankai::Workflows::Testing::Matchers

  let(:wf_class) do
    Class.new(Mankai::Workflows::Workflow) do
      input_schema do
        required(:amount).filled(:integer)
      end

      signal :approve

      def run(amount:)
        res = activity!("activities.double", value: amount)
        wait_for(:approve)
        {"total" => res}
      end
    end
  end

  describe "Client and Handle" do
    it "supports retry (with/without input, validation, open refusal, unknown/cleaned-up) and stable cursor listing" do
      fail_once = Class.new(Mankai::Workflows::Workflow) do
        input_schema do
          required(:n).filled(:integer)
        end

        def run(n:)
          fail_workflow("bad", status: 500) if n < 0
          {"n" => n}
        end
      end

      t0 = Time.utc(2026, 6, 1, 12, 0, 0)
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"calc" => fail_once, "order" => wf_class},
        start_time: t0
      )
      env.stub_activity("activities.double") { |value:| value * 2 }

      expect(env.describe("missing")).to eq(Dry::Monads::Failure(:not_found))
      expect(env.retry("missing")).to eq(Dry::Monads::Failure(:not_found))

      # Faulted run retried with no input reuses recorded input
      env.start("calc", id: "c-1", n: -1).value!
      first_run_id = env.describe("c-1").value!.run_id
      env.advance_time(1)
      retried = env.retry("c-1").value!
      expect(retried.run_id).not_to eq(first_run_id)
      expect(env.describe("c-1").value!.status).to eq(Mankai::Workflows::Status::FAULTED)

      # Retrying with valid new input succeeds; invalid input returns Failure[:invalid_input, errors]
      bad_retry = env.retry("c-1", n: "nope")
      expect(bad_retry).to be_failure
      expect(bad_retry.failure.first).to eq(:invalid_input)

      env.advance_time(1)
      env.retry("c-1", n: 5).value!
      expect(env.describe("c-1").value!.result).to eq({"n" => 5})

      # Retrying an open run returns Failure[:already_started, run_id]
      open_handle = env.start("order", id: "ord-1", amount: 10).value!
      expect(env.retry("ord-1")).to eq(Dry::Monads::Failure[:already_started, open_handle.run_id])

      # Handle delegates signal & describe
      open_handle.signal(:approve).value!
      env.drain!
      expect(open_handle.describe.value!.result).to eq({"total" => 20})

      # Cursor listing newest first with bounded limit
      env.advance_time(1)
      env.start("calc", id: "c-2", n: 1).value!
      env.advance_time(1)
      env.start("calc", id: "c-3", n: 2).value!

      page1 = env.client.list(type: "calc", status: "completed", limit: 2).value!
      expect(page1.items.map(&:workflow_id)).to eq(%w[c-3 c-2])
      expect(page1.next_cursor).to eq(page1.items.last.run_id)

      page2 = env.client.list(type: "calc", status: "completed", limit: 2, after: page1.next_cursor).value!
      expect(page2.items.map(&:workflow_id)).to eq(["c-1"])
      expect(page2.next_cursor).to be_nil

      expect { env.client.list(limit: 0) }.to raise_error(ArgumentError)
      expect { env.client.list(limit: 501) }.to raise_error(ArgumentError)
    end
  end

  describe "Notifications and Logging" do
    it "registers all 19 events up front, publishes only after commit, never on replay, and redacts payloads" do
      bus = Dry::Monitor::Notifications.new(:workflows_test)
      recorded = []
      instrumenter = Mankai::Workflows::Instrumenter.new(bus)
      expect(Mankai::Workflows::Instrumenter::EVENTS.length).to eq(19)
      Mankai::Workflows::Instrumenter::EVENTS.each do |name|
        bus.subscribe(:"mankai.workflows.#{name}") { |evt| recorded << [evt.id, evt.payload] }
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"order" => wf_class},
        notifications: bus
      )
      env.stub_activity("activities.double") { |value:| value * 2 }

      # Rolled-back start publishes nothing
      env.store.transaction do
        env.client.start("order", id: "rb-1", amount: 999).value!
        raise Mankai::Workflows::Store::Rollback
      end
      expect(recorded).to eq([])

      env.start("order", id: "obs-1", amount: 42).value!
      env.signal("obs-1", :approve).value!

      event_ids = recorded.map(&:first)
      expect(event_ids).to include(
        :"mankai.workflows.workflow.started",
        :"mankai.workflows.activity.scheduled",
        :"mankai.workflows.activity.started",
        :"mankai.workflows.activity.completed",
        :"mankai.workflows.signal.received",
        :"mankai.workflows.workflow.completed"
      )
      # Activity scheduled/completed published once even though task 2 replayed task 1
      expect(event_ids.count(:"mankai.workflows.activity.scheduled")).to eq(1)
      expect(event_ids.count(:"mankai.workflows.activity.completed")).to eq(1)

      # No raw workflow input or activity result leaked in payloads
      recorded.each do |(_id, payload)|
        expect(payload).not_to have_key(:input)
        expect(payload).not_to have_key(:result)
        expect(payload.values).not_to include(42, 84)
      end

      # NULL instrumenter skips payload block construction
      built = false
      Mankai::Workflows::Instrumenter::NULL.publish("workflow.started") do
        built = true
        {}
      end
      expect(built).to be(false)
      expect(instrumenter.notifications).to eq(bus)
    end

    it "formats structured kwargs with #tagged and falls back cleanly for stdlib Logger" do
      io = StringIO.new
      stdlib_logger = Logger.new(io)
      Mankai::Workflows::Logging.info(stdlib_logger, "workflow started", workflow_id: "wf-1")
      expect(io.string).to include("[mankai-workflows] workflow started workflow_id=wf-1")

      structured_calls = []
      tagged_logger = Object.new
      tagged_logger.define_singleton_method(:tagged) do |tag, &block|
        structured_calls << [:tag, tag]
        block.call
      end
      tagged_logger.define_singleton_method(:warn) do |msg, **kwargs|
        structured_calls << [:warn, msg, kwargs]
      end

      Mankai::Workflows::Logging.warn(tagged_logger, "non_determinism", workflow_id: "wf-2")
      expect(structured_calls).to eq([[:tag, "mankai-workflows"], [:warn, "non_determinism", {workflow_id: "wf-2"}]])
    end
  end

  describe "Testing.replay and matchers" do
    it "verifies replay compatibility with be_replayable_by and assert_replayable_by" do
      wf_v1 = Class.new(Mankai::Workflows::Workflow) do
        def run
          a = activity!("activities.one")
          b = activity!("activities.two")
          {"a" => a, "b" => b}
        end
      end
      wf_v2 = Class.new(Mankai::Workflows::Workflow) do
        def run
          b = activity!("activities.two")
          a = activity!("activities.one")
          {"a" => a, "b" => b}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"seq" => wf_v1})
      env.stub_activity("activities.one", 1)
      env.stub_activity("activities.two", 2)

      env.start("seq", id: "rep-1").value!
      desc = env.describe("rep-1").value!
      events = env.history("rep-1").value!
      exported_json = Mankai::Workflows::Testing::Replay.export_json(run: desc, events: events)

      expect(exported_json).to be_replayable_by(wf_v1)
      expect(exported_json).not_to be_replayable_by(wf_v2)
      expect(assert_replayable_by(exported_json, wf_v1)).to be(true)
      expect { assert_replayable_by(exported_json, wf_v2) }.to raise_error(
        Mankai::Workflows::Error, /activities\.one.*activities\.two/
      )
    end
  end
end
