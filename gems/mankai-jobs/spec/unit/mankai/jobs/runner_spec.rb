# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Runner do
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

  subject(:runner) { described_class.new(registry: registry, retry_policy: retry_policy) }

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
  end
end
