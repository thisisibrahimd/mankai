# frozen_string_literal: true

RSpec.describe "built-in backends" do
  let(:clock) { FakeClock.new }
  let(:performed) { [] }

  let(:job_class) do
    log = performed
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 2
      config.backoff = 30
      config.jitter = 0
      define_method(:call) do |n:|
        log << n
        n.odd? ? Failure(:odd) : Success()
      end
    end
  end

  let(:registry) { Mankai::Jobs::Registry::Map.new("jobs.count" => job_class.new) }
  let(:runner) { Mankai::Jobs::Runner.new(registry: registry, retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock)) }
  let(:builder) { Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock) }

  describe Mankai::Jobs::Backends::Memory do
    let(:backend) { described_class.new(runner: runner, clock: clock) }
    let(:enqueuer) { Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend) }

    it "holds jobs until drained, runs due jobs, and requeues retries" do
      enqueuer.call("jobs.count", {n: 2})
      enqueuer.call("jobs.count", {n: 3})
      enqueuer.call("jobs.count", {n: 4}, wait: 60)
      expect(performed).to be_empty

      expect(backend.drain.map(&:status)).to eq(%i[succeeded retry])
      expect(performed).to eq([2, 3])
      expect(backend.enqueued.map { _1.args["n"] }).to contain_exactly(3, 4)

      clock.advance(60)
      expect(backend.drain.map(&:status)).to contain_exactly(:failed, :succeeded)
      expect(backend.enqueued).to be_empty
    end
  end

  describe Mankai::Jobs::Backends::Inline do
    it "runs jobs on push and raises when they do not succeed" do
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: described_class.new(runner: runner))

      expect(enqueuer.call("jobs.count", {n: 2})).to be_success
      result = enqueuer.call("jobs.count", {n: 1})
      expect(result.failure.last).to be_a(Mankai::Jobs::JobFailedError)
      expect(performed).to eq([2, 1])
    end

    it "only logs failures when raise_on_failure is false" do
      enqueuer = Mankai::Jobs::Enqueuer.new(
        builder: builder, backend: described_class.new(runner: runner, logger: null_logger, raise_on_failure: false)
      )
      expect(enqueuer.call("jobs.count", {n: 1})).to be_success
    end
  end
end
