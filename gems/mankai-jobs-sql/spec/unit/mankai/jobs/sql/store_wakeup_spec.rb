# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Store, "wake-up signals" do
  let(:recording_wakeup) do
    Class.new do
      attr_reader :signals

      def initialize = @signals = []
      def signal(_db, queues) = @signals << queues
    end.new
  end

  let(:echo_job) do
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 1
      define_method(:call) { |outcome: "ok"| outcome == "ok" ? Success() : Failure(:nope) }
    end
  end

  let(:limited_job) do
    Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 1, duration: 60}
      define_method(:call) { Success() }
    end
  end

  let(:stack) do
    build_stack({"jobs.echo" => echo_job.new, "jobs.limited" => limited_job.new}, wakeup: recording_wakeup)
  end
  let(:enqueuer) { stack.enqueuer }
  let(:signals) { recording_wakeup.signals }

  it "signals once per enqueued batch, with its sorted, distinct queues" do
    enqueuer.call_many([["jobs.echo", {}, {queue: "mailers"}], ["jobs.echo", {}, {queue: "default"}],
                        ["jobs.echo", {}, {queue: "mailers"}]])

    expect(signals).to eq([%w[default mailers]])
  end

  it "doesn't signal for jobs that aren't ready yet" do
    enqueuer.call("jobs.echo", {}, wait: 60)

    expect(signals).to be_empty
  end

  it "signals once per dispatch of due jobs" do
    enqueuer.call_many([["jobs.echo", {}, {wait: 60}], ["jobs.echo", {}, {wait: 60, queue: "low"}]])
    stack.clock.advance(61)
    stack.store.dispatch_scheduled

    expect(signals).to eq([%w[default low]])
  end

  it "signals when a concurrency-limited job is unblocked" do
    enqueuer.call("jobs.limited")
    enqueuer.call("jobs.limited")
    signals.clear
    work_off(stack, limit: 1)

    expect(signals).to eq([%w[default]])
  end

  it "signals when a stopping process releases its claims" do
    enqueuer.call("jobs.echo")
    process_id = stack.store.processes.register(kind: :worker, name: "w", pid: Process.pid, hostname: "test")
    stack.store.claim(["*"], 1, process_id)
    signals.clear
    stack.store.release_claims(process_id)

    expect(signals).to eq([%w[default]])
  end

  it "signals when a failed job is retried by hand" do
    enqueuer.call("jobs.echo", {outcome: "fail"})
    work_off(stack)
    signals.clear
    stack.store.admin.retry_failed([DB[tables[:records]].get(:id)])

    expect(signals).to eq([%w[default]])
  end

  it "signals when a paused queue with waiting jobs is resumed" do
    stack.store.admin.pause("mailers")
    enqueuer.call("jobs.echo", {}, queue: "mailers")
    signals.clear

    stack.store.admin.resume("mailers")
    stack.store.admin.resume("mailers")

    expect(signals).to eq([%w[mailers]])
  end
end
