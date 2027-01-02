# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Runner do
  subject(:runner) { described_class.new(registry: registry, retry_policy: retry_policy) }

  let(:clock) { FakeClock.new }
  let(:calls) { [] }

  let(:job_class) do
    log = calls
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 3
      config.backoff = 10
      config.jitter = 0

      contract { required(:mode).filled(:string) }

      define_method(:call) do |mode:|
        log << mode
        case mode
        when "ok" then Success(:done)
        when "plain" then 42
        when "fail" then Failure(:nope)
        when "raise" then raise ArgumentError, "boom"
        when "discard" then discard(:gone)
        when "snooze" then retry_later(:busy, wait: 99)
        end
      end
    end
  end

  let(:registry) { Mankai::Jobs::Registry::Map.new("jobs.test" => job_class.new) }
  let(:retry_policy) { Mankai::Jobs::RetryPolicy.new(clock: clock) }

  def envelope(mode, attempts: 0, job: "jobs.test")
    Mankai::Jobs::Envelope.new(
      id: "id", job: job, args: {"mode" => mode}, queue: "default", priority: 0,
      scheduled_at: nil, attempts: attempts, enqueued_at: clock.now, concurrency: nil
    )
  end

  it "succeeds on Success and on plain values" do
    expect(runner.call(envelope("ok"))).to have_attributes(status: :succeeded, value: Dry::Monads::Success(:done))
    expect(runner.call(envelope("plain"))).to be_succeeded
  end

  it "retries a Failure with backoff while attempts remain, then fails" do
    first = runner.call(envelope("fail"))
    expect(first).to have_attributes(status: :retry, retry_at: clock.now + 10)
    expect(first.error.message).to eq(":nope")

    expect(runner.call(envelope("fail", attempts: 2))).to be_failed
  end

  it "treats raised errors like failures and keeps the error details" do
    outcome = runner.call(envelope("raise"))

    expect(outcome).to be_retry
    expect(outcome.error).to have_attributes(class_name: "ArgumentError", message: "boom")
    expect(outcome.error.backtrace).not_to be_empty
  end

  it "honours discard and retry_later requests" do
    expect(runner.call(envelope("discard"))).to be_discarded
    expect(runner.call(envelope("snooze"))).to have_attributes(status: :retry, retry_at: clock.now + 99)
  end

  it "fails without retrying when the job is unknown or the arguments no longer validate" do
    expect(runner.call(envelope("ok", job: "jobs.gone"))).to have_attributes(status: :failed)
    expect(runner.call(envelope(""))).to have_attributes(status: :failed)
    expect(calls).to be_empty
  end

  it "runs middleware around the job, outermost first" do
    order = []
    tracer = Struct.new(:name) do
      define_method(:call) do |_envelope, _job, &block|
        order << "#{name}:before"
        block.call.tap { order << "#{name}:after" }
      end
    end
    runner = described_class.new(registry: registry, middleware: [tracer.new("a"), tracer.new("b")])

    runner.call(envelope("ok"))
    expect(order).to eq(%w[a:before b:before b:after a:after])
  end

  describe "#recover" do
    let(:lost) { Mankai::Jobs::ProcessExitError.new("process 42 exited unexpectedly") }

    it "retries a lost run while attempts remain, without running the job" do
      outcome = runner.recover(envelope("ok"), lost)

      expect(outcome).to have_attributes(status: :retry, retry_at: clock.now + 10)
      expect(outcome.error).to have_attributes(class_name: "Mankai::Jobs::ProcessExitError")
      expect(calls).to be_empty
    end

    it "fails a lost run once attempts are used up, and reports the error" do
      reports = []
      runner = described_class.new(registry: registry, retry_policy: retry_policy,
        error_reporter: ->(error, **context) { reports << [error, context[:status]] })

      expect(runner.recover(envelope("ok", attempts: 2), lost)).to be_failed
      expect(reports).to eq([[lost, :failed]])
    end

    it "applies retry_on rules for WorkerLostError" do
      job_class.retry_on Mankai::Jobs::WorkerLostError, attempts: 5, wait: 1

      expect(runner.recover(envelope("ok", attempts: 2), lost)).to have_attributes(status: :retry, retry_at: clock.now + 1)
    end

    it "fails a lost run of an unknown job" do
      expect(runner.recover(envelope("ok", job: "jobs.gone"), lost)).to be_failed
    end

    it "falls back to failed instead of escaping when retry policy or backoff raises during recover" do
      job_class.config.backoff = ->(_attempt) { Float::INFINITY }
      expect(runner.recover(envelope("ok"), lost)).to have_attributes(status: :failed)
    end
  end

  describe ".accepts?" do
    it "does not walk super_method when a subclass overrides #call without ** or ..." do
      parent = Class.new(Mankai::Jobs::Job) do
        def call(mode:, envelope: nil)
          [mode, envelope]
        end
      end
      child = Class.new(parent) do
        def call(mode:)
          mode
        end
      end
      forwarding = Class.new(parent) do
        def call(mode:, **)
          super
        end
      end
      forward_all = Class.new(parent) do
        def call(...)
          super
        end
      end

      expect(described_class.accepts?(parent.new, :envelope)).to be(true)
      expect(described_class.accepts?(child.new, :envelope)).to be(false)
      expect(described_class.accepts?(forwarding.new, :envelope)).to be(true)
      expect(described_class.accepts?(forward_all.new, :envelope)).to be(true)

      child_runner = described_class.new(registry: Mankai::Jobs::Registry::Map.new("jobs.child" => child.new))
      outcome = child_runner.call(envelope("ok", job: "jobs.child"))
      expect(outcome).to have_attributes(status: :succeeded, value: "ok")
    end
  end

  it "passes Runner's clock to the default RetryPolicy" do
    runner_with_clock = described_class.new(registry: registry, clock: clock)
    outcome = runner_with_clock.call(envelope("fail"))

    expect(outcome).to have_attributes(status: :retry, retry_at: clock.now + 10)
  end

  it "passes the raised exception to two-argument config.backoff callables" do
    seen = []
    job_class.config.backoff = lambda do |attempt, error|
      seen << [attempt, error]
      5
    end

    outcome = runner.call(envelope("raise"))
    expect(outcome).to have_attributes(status: :retry, retry_at: clock.now + 5)
    expect(seen.first.first).to eq(1)
    expect(seen.first.last).to be_a(ArgumentError)
  end

  it "caps exponential and polynomial backoffs at high attempt counts without overflow" do
    expect(Mankai::Jobs::Backoff.delay(:exponential, 1024, jitter: 0.15)).to be_finite
    expect(Mankai::Jobs::Backoff.delay(:polynomial, 10_000, jitter: 0.15)).to be_finite
    expect(Mankai::Jobs::Backoff.delay(:exponential, 1024, jitter: 0)).to eq(Mankai::Jobs::Backoff::MAX_DELAY)
    expect(Mankai::Jobs::Backoff.delay(:polynomial, 10_000, jitter: 0)).to eq(Mankai::Jobs::Backoff::MAX_DELAY)

    job_class.config.max_attempts = 2000
    job_class.config.backoff = :exponential
    job_class.config.jitter = 0.15
    outcome = runner.call(envelope("raise", attempts: 1024))
    expect(outcome).to be_retry
    expect(outcome.retry_at).to be_a(Time)
  end

  it "rejects invalid backoff values in Backoff and falls back to failed inside Runner#call" do
    [Float::INFINITY, Float::NAN, -1, Complex(1, 0), ->(_) { Float::NAN }, ->(_) { -5 }].each do |bad|
      expect { Mankai::Jobs::Backoff.delay(bad, 1) }.to raise_error(Mankai::Jobs::ConfigurationError)
    end

    job_class.config.backoff = ->(_attempt) { raise "broken backoff" }
    outcome = runner.call(envelope("raise"))
    expect(outcome).to be_failed
    expect(outcome.error.class_name).to eq("ArgumentError")

    job_class.retry_on StandardError, attempts: 5, wait: 1
    failure_outcome = runner.call(envelope("fail"))
    expect(failure_outcome).to be_failed
    expect(failure_outcome.error.message).to eq(":nope")
  end

  it "treats perform-time SerializationError as a final failure without retrying" do
    bad_serializer = Object.new
    bad_serializer.define_singleton_method(:load) { |_args| raise Mankai::Jobs::SerializationError, "corrupt args" }
    runner_with_bad_serializer = described_class.new(
      registry: registry, retry_policy: retry_policy, serializer: bad_serializer
    )

    outcome = runner_with_bad_serializer.call(envelope("ok"))
    expect(outcome).to be_failed
    expect(outcome.error.class_name).to eq("Mankai::Jobs::SerializationError")
  end

  it "rescues raising outcome subscribers so Runner#call still runs reporter and after_discard" do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    notifications.subscribe(instrumenter.event_id(:fail)) { raise "subscriber exploded" }

    reported = []
    discarded = []
    job_class.after_discard { |_envelope, error| discarded << error }
    observed_runner = described_class.new(
      registry: registry,
      retry_policy: retry_policy,
      instrumenter: instrumenter,
      error_reporter: ->(error, **_ctx) { reported << error }
    )

    outcome = observed_runner.call(envelope("raise", attempts: 2))
    expect(outcome).to be_failed
    expect(reported.size).to eq(1)
    expect(discarded.size).to eq(1)
  end
end
