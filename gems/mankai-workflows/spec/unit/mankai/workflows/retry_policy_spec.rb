# frozen_string_literal: true

RSpec.describe Mankai::Workflows::RetryPolicy do
  describe "#delay_for" do
    [
      [:constant, 5, nil, [5.0, 5.0, 5.0, 5.0]],
      [:linear, 2, nil, [2.0, 4.0, 6.0, 8.0]],
      [:linear, 2, 5, [2.0, 4.0, 5.0, 5.0]],
      [:exponential, 1, nil, [1.0, 2.0, 4.0, 8.0]],
      [:exponential, 1, 5, [1.0, 2.0, 4.0, 5.0]]
    ].each do |backoff, delay, max_delay, expected|
      it "computes #{backoff} backoff (delay=#{delay}, max_delay=#{max_delay.inspect})" do
        policy = described_class.new(backoff: backoff, delay: delay, max_delay: max_delay, max_attempts: 5)
        actual = (1..4).map { |attempt| policy.delay_for(attempt) }
        expect(actual).to eq(expected)
      end
    end

    it "adds seconds-range jitter within bounds" do
      policy = described_class.new(backoff: :constant, delay: 10, jitter: 0.5..1.5, max_attempts: 3)
      rng = Random.new(123)
      samples = Array.new(20) { policy.delay_for(1, random: rng) }

      expect(samples).to all(be >= 10.5)
      expect(samples).to all(be <= 11.5)
      expect(samples.uniq.size).to be > 1
    end

    it "caps extreme attempt counts without overflow" do
      policy = described_class.new(backoff: :exponential, delay: 10, max_attempts: :unlimited)
      delay = policy.delay_for(10_000)
      expect(delay).to be_finite
      expect(delay).to eq(described_class::MAX_COMPUTED_DELAY)
    end
  end

  describe "#retry?" do
    it "respects max_attempts, max_duration, max_attempt_duration, discard_on, and retry_on" do
      policy = described_class.new(
        max_attempts: 4,
        max_duration: 60,
        max_attempt_duration: 10,
        retry_on: [StandardError],
        discard_on: [ArgumentError]
      )

      expect(policy.retry?(attempt: 1, error_class: RuntimeError)).to be(true)
      expect(policy.retry?(attempt: 4, error_class: RuntimeError)).to be(false)
      expect(policy.retry?(attempt: 1, error_class: ArgumentError)).to be(false)
      expect(policy.retry?(attempt: 1, error_class: RuntimeError, elapsed: 60)).to be(false)
      expect(policy.retry?(attempt: 1, error_class: RuntimeError, attempt_elapsed: 11)).to be(false)
    end

    it "round-trips through JSON cleanly" do
      policy = described_class.new(
        backoff: :exponential,
        delay: 1.5,
        max_delay: 30,
        jitter: 0.1..0.5,
        max_attempts: 4,
        max_attempt_duration: 15,
        max_duration: 120,
        retry_on: [RuntimeError],
        discard_on: [ArgumentError]
      )

      restored = described_class.from_h(JSON.parse(JSON.generate(policy.to_h)))
      expect(restored).to eq(policy)
    end
  end

  describe "validation" do
    it "rejects NaN, Infinity, Complex, negative values, invalid jitter ranges, and overflow numbers" do
      expect { described_class.new(backoff: :bogus) }.to raise_error(ArgumentError)
      expect { described_class.new(delay: Float::NAN) }.to raise_error(ArgumentError)
      expect { described_class.new(delay: Float::INFINITY) }.to raise_error(ArgumentError)
      expect { described_class.new(delay: Complex(1, 0)) }.to raise_error(ArgumentError)
      expect { described_class.new(delay: -1) }.to raise_error(ArgumentError)
      expect { described_class.new(delay: 10**400) }.to raise_error(ArgumentError)
      expect { described_class.new(jitter: 2..1) }.to raise_error(ArgumentError)
      expect { described_class.new(jitter: -1..1) }.to raise_error(ArgumentError)
      expect { described_class.new(max_attempts: 0) }.to raise_error(ArgumentError)
    end
  end

  describe Mankai::Workflows::Timeouts do
    it "validates finite positive timeouts and round-trips through JSON" do
      t = described_class.new(schedule_to_start: 5, start_to_close: 30, schedule_to_close: 60)
      expect(described_class.from_h(JSON.parse(JSON.generate(t.to_h)))).to eq(t)

      expect { described_class.new(start_to_close: 0) }.to raise_error(ArgumentError)
      expect { described_class.new(start_to_close: Float::NAN) }.to raise_error(ArgumentError)
      expect { described_class.new(start_to_close: Float::INFINITY) }.to raise_error(ArgumentError)
      expect { described_class.new(start_to_close: 10**400) }.to raise_error(ArgumentError)
    end
  end
end
