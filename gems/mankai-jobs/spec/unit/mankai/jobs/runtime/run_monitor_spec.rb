# frozen_string_literal: true

require "dry/monitor"

RSpec.describe Mankai::Jobs::Runtime::RunMonitor do
  let(:now) { [0.0] }
  let(:clock) { -> { now.first } }
  let(:events) { [] }
  let(:reports) { [] }
  let(:hung_envelopes) { [] }
  let(:instrumenter) do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    notifications.subscribe(:"mankai.jobs.hung") { |event| events << event.payload }
    instrumenter
  end
  let(:monitor) do
    described_class.new(instrumenter: instrumenter, error_reporter: ->(error, **context) { reports << [error, context] },
      clock: clock, on_hung: ->(envelopes) { hung_envelopes.concat(envelopes) })
  end

  def envelope(id = "id-1")
    Mankai::Jobs::Envelope.new(id: id, job: "jobs.import", args: {}, queue: "default", priority: 0,
      scheduled_at: nil, attempts: 2, enqueued_at: Time.now, concurrency: nil)
  end

  def advance(seconds) = now[0] += seconds

  # Runs a watched run on its own thread until `release` is pushed.
  def blocked_run(envelope, time_limit)
    release = Thread::Queue.new
    started = Thread::Queue.new
    thread = Thread.new do
      monitor.watch(envelope, time_limit) do
        started << true
        release.pop
        :finished
      end
    end
    started.pop
    [thread, release]
  end

  it "reports a run without a timeout once it passes hung_after, and only once" do
    thread, release = blocked_run(envelope, Mankai::Jobs::TimeLimit.new)

    advance(3599)
    expect(monitor.check).to be_empty

    advance(1)
    expect(monitor.check.map { _1.envelope.id }).to eq(["id-1"])
    advance(600)
    expect(monitor.check).to be_empty

    expect(events.size).to eq(1)
    expect(events.first).to include(running_for: 3600.0, time_limit: nil)
    expect(events.first[:backtrace]).to all(be_a(String))
    error, context = reports.first
    expect(error).to be_a(Mankai::Jobs::JobHungError).and be_a(Mankai::Jobs::JobTimeoutError)
    expect(error.message).to eq("jobs.import id-1 has been running for 3600s (no timeout)")
    expect(error.backtrace).to eq(events.first[:backtrace])
    expect(context).to eq(job: "jobs.import", id: "id-1", attempts: 3, status: :hung)
    expect(hung_envelopes.map(&:id)).to eq(["id-1"])
  ensure
    release&.push(true)
    thread&.join
  end

  it "reports a run with a timeout once it is hung_grace past it" do
    thread, release = blocked_run(envelope, Mankai::Jobs::TimeLimit.new(30))

    advance(89)
    expect(monitor.check).to be_empty
    advance(1)
    expect(monitor.check.size).to eq(1)
    expect(events.first).to include(time_limit: 30)
    expect(reports.first.first.message).to end_with("(its 30s timeout)")
  ensure
    release&.push(true)
    thread&.join
  end

  it "never interrupts the run, and forgets it once it returns" do
    thread, release = blocked_run(envelope, Mankai::Jobs::TimeLimit.new)
    advance(4000)
    monitor.check

    expect(thread).to be_alive
    release.push(true)
    expect(thread.value).to eq(:finished)
    expect(monitor.running).to eq(0)
  end

  it "turns off reports for runs without a timeout when hung_after is nil" do
    quiet = described_class.new(hung_after: nil, clock: clock)
    quiet.watch(envelope, Mankai::Jobs::TimeLimit.new) do
      advance(1_000_000)
      expect(quiet.check).to be_empty
    end
  end

  it "checks often enough for its grace period" do
    expect(described_class.new(hung_grace: 60).interval).to eq(10)
    expect(described_class.new(hung_grace: 6).interval).to eq(3.0)
    expect(described_class.new(hung_grace: 0.5).interval).to eq(1)
  end

  it "rejects invalid thresholds" do
    expect { described_class.new(hung_after: 0) }.to raise_error(Mankai::Jobs::ConfigurationError, /hung_after/)
    expect { described_class.new(hung_grace: "1m") }.to raise_error(Mankai::Jobs::ConfigurationError, /hung_grace/)
  end

  it "keeps checking when the error reporter fails" do
    log = StringIO.new
    failing = described_class.new(error_reporter: ->(*) { raise "reporter down" }, logger: Logger.new(log),
      clock: clock)
    failing.watch(envelope, Mankai::Jobs::TimeLimit.new) do
      advance(3600)
      expect(failing.check.size).to eq(1)
    end
    expect(log.string).to include("reporter down")
  end

  it "still calls error_reporter and on_hung when a :hung subscriber raises" do
    notifications = Dry::Monitor::Notifications.new(:test)
    broken_instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    notifications.subscribe(:"mankai.jobs.hung") { raise "subscriber boom" }
    log = StringIO.new
    reported = []
    restarted = []
    mon = described_class.new(
      instrumenter: broken_instrumenter,
      error_reporter: ->(error, **) { reported << error },
      on_hung: ->(envelopes) { restarted.concat(envelopes) },
      logger: Logger.new(log),
      clock: clock
    )

    mon.watch(envelope, Mankai::Jobs::TimeLimit.new) do
      advance(3600)
      expect(mon.check.size).to eq(1)
    end
    expect(reported.size).to eq(1)
    expect(restarted.map(&:id)).to eq(["id-1"])
    expect(log.string).to include("subscriber boom")
  end

  it "is idempotent across repeated start and stop calls" do
    monitor.start
    first_timer = monitor.instance_variable_get(:@timer)
    monitor.start
    expect(monitor.instance_variable_get(:@timer)).to equal(first_timer)

    monitor.stop
    expect(monitor.instance_variable_get(:@timer)).to be_nil
    expect { monitor.stop }.not_to raise_error
  end
end
