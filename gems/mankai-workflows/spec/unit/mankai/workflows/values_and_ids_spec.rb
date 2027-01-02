# frozen_string_literal: true

RSpec.describe "Errors, Problem, Status, and IDs" do
  describe "Error hierarchy" do
    it "inherits all custom exceptions from Mankai::Workflows::Error < StandardError" do
      expect(Mankai::Workflows::Error.superclass).to eq(StandardError)
      %w[
        ConfigurationError
        IllegalCallError
        NonDeterminismError
        ActivityFailedError
        UnsupportedError
        CancelledError
      ].each do |name|
        klass = Mankai::Workflows.const_get(name)
        expect(klass < Mankai::Workflows::Error).to be(true)
      end
    end
  end

  describe Mankai::Workflows::Problem do
    it "is an immutable Data value with core CNCF constructors and JSON round-trip" do
      details = {"exception" => "ArgumentError", "nested" => [1, 2]}
      problem = described_class.runtime(detail: "bad arg", details: details)
      details["exception"] = "Mutated"

      expect(problem).to be_frozen
      expect(problem.type).to eq("runtime")
      expect(problem.status).to eq(500)
      expect(problem.details["exception"]).to eq("ArgumentError")
      expect(problem.details).to be_frozen

      round_tripped = described_class.from_h(JSON.parse(JSON.generate(problem.to_h)))
      expect(round_tripped).to eq(problem)

      expect(described_class.timeout.status).to eq(408)
      expect(described_class.activity.status).to eq(500)
      expect(described_class.validation.status).to eq(400)
      expect(described_class.configuration.status).to eq(400)
      expect(described_class.non_determinism.status).to eq(500)
      expect(described_class.history_too_large.status).to eq(500)
    end
  end

  describe Mankai::Workflows::Status do
    it "defines CNCF statuses and close reasons" do
      expect(described_class::ALL).to eq(%w[pending running waiting suspended cancelled faulted completed])
      expect(described_class::CLOSED).to eq(%w[cancelled faulted completed])
      expect(described_class::CLOSE_REASONS).to eq(%w[completed continued_as_new cancelled terminated faulted timed_out])
      expect(described_class.closed?("completed")).to be(true)
      expect(described_class.open?("waiting")).to be(true)
    end
  end

  describe Mankai::Workflows::IDs do
    it "generates run, wf, and sig ids with default and custom delimiters" do
      ids = described_class.new
      expect(ids.generate_run_id).to match(/\Arun_[0-9a-hjkmnp-tv-z]{26}\z/)
      expect(ids.generate_workflow_id).to match(/\Awf_[0-9a-hjkmnp-tv-z]{26}\z/)
      expect(ids.generate_signal_id).to match(/\Asig_[0-9a-hjkmnp-tv-z]{26}\z/)

      custom = described_class.new(delimiter: "::")
      expect(custom.generate_run_id).to match(/\Arun::[0-9a-hjkmnp-tv-z]{26}\z/)
      expect(described_class::RUN_ID_COLUMN_LENGTH).to eq(37)
    end

    it "wraps Mankai::ID::ConfigurationError in Mankai::Workflows::ConfigurationError preserving cause" do
      expect {
        described_class.new(delimiter: "too-long-delimiter")
      }.to raise_error(Mankai::Workflows::ConfigurationError) { |error|
        expect(error.cause).to be_a(Mankai::ID::ConfigurationError)
      }
    end

    it "generates deterministic unprefixed lowercase ULIDs" do
      ids = described_class.new
      t = Time.utc(2026, 6, 1, 12, 0, 0)
      a = ids.deterministic_ulid(time: t, random: Random.new(42))
      b = ids.deterministic_ulid(time: t, random: Random.new(42))
      expect(a).to eq(b)
      expect(a).to match(/\A[0-9a-hjkmnp-tv-z]{26}\z/)
    end

    it "validates workflow_id length, encoding, and NUL bytes" do
      ids = described_class.new
      expect(ids.validate_workflow_id("order-7")).to eq(Dry::Monads::Success("order-7"))
      expect(ids.validate_workflow_id("")).to eq(Dry::Monads::Failure(:invalid_workflow_id))
      expect(ids.validate_workflow_id("a" * 256)).to eq(Dry::Monads::Failure(:invalid_workflow_id))
      expect(ids.validate_workflow_id("order\x007")).to eq(Dry::Monads::Failure(:invalid_workflow_id))
      expect(ids.validate_workflow_id(123)).to eq(Dry::Monads::Failure(:invalid_workflow_id))
    end
  end
end
