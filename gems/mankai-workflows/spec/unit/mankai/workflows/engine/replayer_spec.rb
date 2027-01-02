# frozen_string_literal: true

RSpec.describe Mankai::Workflows::Engine::Replayer do
  let(:ids) { Mankai::Workflows::IDs.new }
  let(:replayer) { described_class.new(ids: ids) }
  let(:t0) { Time.utc(2026, 6, 1, 11, 0, 0) }

  def build_run(workflow_id: "wf-1", run_id: ids.generate_run_id(time: t0), type: "demo", input: {})
    Mankai::Workflows::RunDescription.new(
      workflow_id: workflow_id,
      run_id: run_id,
      type: type,
      status: Mankai::Workflows::Status::RUNNING,
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: input,
      history_length: 1,
      started_at: t0,
      updated_at: t0
    )
  end

  def event(seq, type, data = {}, at: t0)
    Mankai::Workflows::HistoryEvent.new(seq: seq, type: type, data: data, recorded_at: at)
  end

  it "replays recorded activities and detects reordered activities as NonDeterminismError" do
    wf_v1 = Class.new(Mankai::Workflows::Workflow) do
      def run
        a = activity!("activities.first")
        b = activity!("activities.second")
        {"a" => a, "b" => b}
      end
    end

    wf_v2_swapped = Class.new(Mankai::Workflows::Workflow) do
      def run
        b = activity!("activities.second")
        a = activity!("activities.first")
        {"a" => a, "b" => b}
      end
    end

    run = build_run
    history = [
      event(1, Mankai::Workflows::Engine::Events::WORKFLOW_STARTED, {"type" => "demo", "input" => {}}, at: t0),
      event(2, Mankai::Workflows::Engine::Events::ACTIVITY_SCHEDULED, {"key" => "activities.first"}, at: t0),
      event(3, Mankai::Workflows::Engine::Events::ACTIVITY_COMPLETED, {"scheduled_seq" => 2, "result" => 1}, at: t0 + 1)
    ]

    ok = replayer.call(workflow: wf_v1.new, run: run, history: history)
    expect(ok.waiting).to be(true)
    expect(ok.commands.length).to eq(1)
    expect(ok.commands.first).to be_a(Mankai::Workflows::Engine::Commands::ScheduleActivity)
    expect(ok.commands.first.key).to eq("activities.second")

    expect {
      replayer.call(workflow: wf_v2_swapped.new, run: run, history: history)
    }.to raise_error(
      Mankai::Workflows::NonDeterminismError,
      /activities\.first.*activities\.second/
    )
  end

  it "isolates concurrent worker threads replaying the same memoized workflow component" do
    shared_workflow = Class.new(Mankai::Workflows::Workflow) do
      query :observed do
        @observed
      end

      def run(tag:)
        @observed = tag
        activity("activities.step", tag: tag)
        {"tag" => @observed}
      end
    end.new

    barrier = Queue.new
    threads = Array.new(8) do |idx|
      Thread.new do
        barrier.pop
        run = build_run(workflow_id: "wf-#{idx}", run_id: ids.generate_run_id(time: t0 + idx), input: {"tag" => "run-#{idx}"})
        history = [
          event(1, Mankai::Workflows::Engine::Events::WORKFLOW_STARTED, {"type" => "demo", "input" => {"tag" => "run-#{idx}"}}, at: t0)
        ]
        res = replayer.query(workflow: shared_workflow, run: run, history: history, query_name: :observed)
        [idx, res.value!]
      end
    end

    8.times { barrier << :go }
    results = threads.map(&:value)
    results.each do |idx, observed|
      expect(observed).to eq("run-#{idx}")
    end
    expect(shared_workflow.instance_variable_defined?(:@observed)).to be(false)
  end

  it "provides deterministic now, random, uuid, ulid, and JSON-round-tripped side_effect across replays" do
    calls = 0
    wf = Class.new(Mankai::Workflows::Workflow) do
      define_method(:run) do
        branch = now.hour < 12 ? "morning" : "afternoon"
        ids_pair = [ulid, ulid]
        uid = uuid
        rnd = random.rand(10_000)
        flag = side_effect do
          calls += 1
          {enabled: true, count: calls}
        end
        {"branch" => branch, "ulids" => ids_pair, "uuid" => uid, "rand" => rnd, "flag" => flag}
      end
    end

    run = build_run(run_id: "run_01j00000000000000000000001")
    h1 = [event(1, Mankai::Workflows::Engine::Events::WORKFLOW_STARTED, {"type" => "demo", "input" => {}}, at: t0)]

    first = replayer.call(workflow: wf.new, run: run, history: h1)
    side_cmd = first.commands.find { |c| c.is_a?(Mankai::Workflows::Engine::Commands::RecordSideEffect) }
    complete1 = first.commands.find { |c| c.is_a?(Mankai::Workflows::Engine::Commands::CompleteWorkflow) }

    expect(calls).to eq(1)
    expect(complete1.result["flag"]).to eq({"enabled" => true, "count" => 1})
    expect(complete1.result["branch"]).to eq("morning")
    expect(complete1.result["ulids"]).to all(match(/\A[0-9a-hjkmnp-tv-z]{26}\z/))

    h2 = h1 + [
      event(2, Mankai::Workflows::Engine::Events::SIDE_EFFECT_RECORDED, {"value" => side_cmd.value}, at: t0)
    ]
    second = replayer.call(workflow: wf.new, run: run, history: h2)
    complete2 = second.commands.find { |c| c.is_a?(Mankai::Workflows::Engine::Commands::CompleteWorkflow) }

    expect(calls).to eq(1)
    expect(complete2.result).to eq(complete1.result)
  end
end
