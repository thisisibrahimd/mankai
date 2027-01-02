# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Steps do
  include Dry::Monads[:result]

  describe "#step" do
    it "does not mark a step completed or clear its cursor when the block returns Failure" do
      steps = described_class.new

      result = steps.step(:process, start: 0) do |step|
        step.set!(5)
        Failure(:rate_limited)
      end

      expect(result).to eq(Failure(:rate_limited))
      expect(steps.completed?(:process)).to be(false)
      expect(steps.progress).to eq("completed" => [], "current" => "process", "cursor" => 5)
    end

    it "marks a step completed when the block returns Success or a plain value" do
      steps = described_class.new

      expect(steps.step(:first) { Success(:ok) }).to eq(Success(:ok))
      expect(steps.step(:second) { :done }).to eq(:done)
      expect(steps.completed?(:first)).to be(true)
      expect(steps.completed?(:second)).to be(true)
      expect(steps.progress).to eq("completed" => %w[first second], "current" => nil, "cursor" => nil)
    end

    it "persists progress when Step#cursor= is assigned directly" do
      steps = described_class.new

      steps.step(:scan, start: 0) do |step|
        step.cursor = 42
        expect(step.cursor).to eq(42)
        Failure(:retry_me)
      end

      expect(steps.progress).to eq("completed" => [], "current" => "scan", "cursor" => 42)
    end
  end

  describe "end-to-end resume on Failure, snooze, retry_later, and discard" do
    let(:clock) { FakeClock.new }

    def build_queue(job_class)
      registry = Mankai::Jobs::Registry::Map.new({"work" => job_class.new})
      runner = Mankai::Jobs::Runner.new(
        registry: registry,
        retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock),
        clock: clock
      )
      builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
      backend = Mankai::Jobs::Backends::Memory.new(runner: runner, clock: clock)
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)
      [enqueuer, backend]
    end

    it "re-runs a snoozed step from its persisted cursor instead of skipping it" do
      seen = []
      snoozed_once = false

      job_class = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 3
        config.jitter = 0

        define_method(:call) do |steps:|
          steps.step(:prepare) { seen << :prepare }
          outcome = steps.step(:fetch, start: 0) do |step|
            seen << [:fetch, step.cursor]
            unless snoozed_once
              snoozed_once = true
              step.cursor = 10
              next snooze(5)
            end
            seen << [:fetch_done, step.cursor]
            Success()
          end
          return outcome if outcome.is_a?(Dry::Monads::Result::Failure)

          steps.step(:finish) { seen << :finish }
          Success()
        end
      end

      enqueuer, backend = build_queue(job_class)
      enqueuer.call("work")
      backend.drain

      expect(seen).to eq([:prepare, [:fetch, 0]])

      clock.advance(5)
      backend.drain

      expect(seen).to eq([:prepare, [:fetch, 0], [:fetch, 10], [:fetch_done, 10], :finish])
    end

    it "re-runs a retry_later step from its saved cursor" do
      seen = []
      retried_once = false

      job_class = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 3
        config.jitter = 0

        define_method(:call) do |steps:|
          outcome = steps.step(:sync, start: 1) do |step|
            seen << step.cursor
            unless retried_once
              retried_once = true
              step.advance!(2)
              next retry_later(:temporary, wait: 3)
            end
            Success()
          end
          return outcome if outcome.is_a?(Dry::Monads::Result::Failure)

          seen << :done
          Success()
        end
      end

      enqueuer, backend = build_queue(job_class)
      enqueuer.call("work")
      backend.drain
      expect(seen).to eq([1])

      clock.advance(3)
      backend.drain
      expect(seen).to eq([1, 2, :done])
    end

    it "re-runs a step returning a plain Failure on retry" do
      seen = []
      failed_once = false

      job_class = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 3
        config.jitter = 0
        config.backoff = ->(_) { 1 }

        define_method(:call) do |steps:|
          outcome = steps.step(:charge, start: "a") do |step|
            seen << step.cursor
            unless failed_once
              failed_once = true
              step.set!("b")
              next Failure(:gateway_timeout)
            end
            Success()
          end
          return outcome if outcome.is_a?(Dry::Monads::Result::Failure)

          seen << :charged
          Success()
        end
      end

      enqueuer, backend = build_queue(job_class)
      enqueuer.call("work")
      backend.drain
      expect(seen).to eq(["a"])

      clock.advance(1)
      backend.drain
      expect(seen).to eq(["a", "b", :charged])
    end

    it "keeps a discarded step incomplete with its cursor recorded in metadata" do
      job_class = Class.new(Mankai::Jobs::Job) do
        define_method(:call) do |steps:|
          steps.step(:audit, start: 0) do |step|
            step.cursor = 7
            discard(:invalid_record)
          end
        end
      end

      enqueuer, backend = build_queue(job_class)
      enqueuer.call("work")
      backend.drain
      outcome = backend.outcomes.first

      expect(outcome).to be_discarded
      expect(outcome.metadata[Mankai::Jobs::Steps::METADATA_KEY]).to eq(
        "completed" => [], "current" => "audit", "cursor" => 7
      )
    end
  end
end
