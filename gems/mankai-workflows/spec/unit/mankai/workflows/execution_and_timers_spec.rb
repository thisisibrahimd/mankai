# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe "Workflow execution and durable timers" do
  let(:greet_activity) do
    Class.new(Mankai::Workflows::Activity) do
      def call(name:)
        {greeting: "hi #{name}"}
      end
    end
  end

  let(:simple_workflow) do
    Class.new(Mankai::Workflows::Workflow) do
      def run(name:)
        activity!("activities.greet", name: name)
      end
    end
  end

  it "records WorkflowStarted, ActivityScheduled, ActivityCompleted at positions 1, 2, 3 and returns JSON-normalized result" do
    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"greet" => simple_workflow},
      activities: {"activities.greet" => greet_activity}
    )

    handle = env.start("greet", name: "ada").value!
    desc = env.describe(handle.workflow_id).value!
    events = env.history(handle.workflow_id).value!

    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.close_reason).to eq("completed")
    expect(desc.result).to eq({"greeting" => "hi ada"})
    expect(events.map(&:seq)).to eq([1, 2, 3, 4])
    expect(events.first(3).map(&:type)).to eq(%w[WorkflowStarted ActivityScheduled ActivityCompleted])
    expect(events[3].type).to eq("WorkflowCompleted")
  end

  it "rolls back all writes when a workflow task crashes before commit" do
    env = Mankai::Workflows::Testing::Environment.new(
      workflows: {"greet" => simple_workflow},
      activities: {"activities.greet" => greet_activity}
    )
    run = env.client.start("greet", id: "crash-1", name: "ada").value!

    expect {
      env.store.transaction do
        env.executor.run_workflow_task(workflow_id: run.workflow_id, run_id: run.run_id)
        raise StandardError, "simulated crash before commit"
      end
    }.to raise_error(StandardError, /simulated crash/)

    expect(env.history("crash-1").value!.map(&:type)).to eq(["WorkflowStarted"])
    expect(env.describe("crash-1").value!.status).to eq(Mankai::Workflows::Status::PENDING)

    env.drain!
    expect(env.describe("crash-1").value!.status).to eq(Mankai::Workflows::Status::COMPLETED)
  end

  it "executes durable sleep across multiple days without firing early" do
    sleep_wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        started = now.iso8601
        self.sleep(3 * 86_400)
        {"started" => started, "resumed" => now.iso8601}
      end
    end

    t0 = Time.utc(2026, 6, 1, 10, 0, 0)
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"sleeper" => sleep_wf}, start_time: t0)

    env.start("sleeper", id: "sleep-1").value!
    expect(env.describe("sleep-1").value!.status).to eq(Mankai::Workflows::Status::WAITING)

    env.advance_time(2 * 86_400)
    expect(env.describe("sleep-1").value!.status).to eq(Mankai::Workflows::Status::WAITING)

    env.advance_time(86_400)
    desc = env.describe("sleep-1").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.result).to eq({
      "started" => "2026-06-01T10:00:00Z",
      "resumed" => "2026-06-04T10:00:00Z"
    })
  end

  it "re-schedules timer_fired if invoked before the timer's fire_at time" do
    sleep_wf = Class.new(Mankai::Workflows::Workflow) do
      def run
        self.sleep(60)
        "awake"
      end
    end

    t0 = Time.utc(2026, 6, 1, 10, 0, 0)
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"sleeper" => sleep_wf}, start_time: t0)
    handle = env.start("sleeper", id: "early-timer").value!

    res = env.executor.fire_timer(workflow_id: handle.workflow_id, run_id: handle.run_id, seq: 2)
    expect(res).to eq(Dry::Monads::Success(:rescheduled))
    expect(env.history("early-timer").value!.map(&:type)).not_to include("TimerFired")
  end

  it "cancels a wait timeout timer when the signal arrives early and never records TimerFired" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :approved
      def run
        sig = wait_for(:approved, timeout: 86_400)
        {"got" => sig&.name&.to_s}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"wait" => wf})
    env.start("wait", id: "w-1").value!
    env.advance_time(3600)
    env.signal("w-1", :approved).value!
    env.advance_time(90_000)

    desc = env.describe("w-1").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.result).to eq({"got" => "approved"})
    expect(env.history("w-1").value!.map(&:type)).to include("TimerCancelled")
    expect(env.history("w-1").value!.map(&:type)).not_to include("TimerFired")
  end

  it "runs on Mankai::Jobs::Backends::Memory with priority -10 on mankai-workflows queue" do
    container = {}
    registry = Mankai::Workflows::Registry.new(
      workflows: {"greet" => "workflows.greet"},
      container: container,
      validate_keys: false
    )
    container["workflows.greet"] = simple_workflow.new
    container["activities.greet"] = greet_activity.new

    job_registry = Mankai::Jobs::Registry::Library.new(
      inner: Mankai::Jobs::Registry::Container.new(container),
      container: container,
      map: Mankai::Workflows::LIBRARY_JOBS
    )
    runner = Mankai::Jobs::Runner.new(registry: job_registry)
    jobs_backend = Mankai::Jobs::Backends::Memory.new(runner: runner)
    enqueuer = Mankai::Jobs::Enqueuer.new(
      builder: Mankai::Jobs::EnvelopeBuilder.new(registry: job_registry),
      backend: jobs_backend
    )
    store = Mankai::Workflows::Stores::Memory.new
    dispatcher = Mankai::Workflows::Engine::Dispatcher.new(enqueuer: enqueuer)
    executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
    container["workflows.jobs.workflow_task"] = Mankai::Workflows::Jobs::WorkflowTask.new(executor: executor)
    container["workflows.jobs.activity_task"] = Mankai::Workflows::Jobs::ActivityTask.new(executor: executor)
    container["workflows.jobs.timer_fired"] = Mankai::Workflows::Jobs::TimerFired.new(executor: executor)
    container["workflows.jobs.activity_watchdog"] = Mankai::Workflows::Jobs::ActivityWatchdog.new(executor: executor)
    container["workflows.jobs.cleanup"] = Mankai::Workflows::Jobs::Cleanup.new(store: store)

    client = Mankai::Workflows::Client.new(executor: executor)
    handle = client.start("greet", id: "jobs-mem-1", name: "grace").value!

    enqueued = jobs_backend.enqueued
    expect(enqueued.length).to eq(1)
    envelope = enqueued.first
    expect(envelope.job).to eq("mankai.workflows.task")
    expect(envelope.queue).to eq(Mankai::Workflows::DEFAULT_QUEUE)
    expect(envelope.priority).to eq(Mankai::Workflows::DEFAULT_TASK_PRIORITY)
    expect(envelope.args).to eq({"workflow_id" => handle.workflow_id, "run_id" => handle.run_id})

    jobs_backend.drain
    expect(client.describe("jobs-mem-1").value!.result).to eq({"greeting" => "hi grace"})
  end
end
