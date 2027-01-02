# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Performable do
  let(:now) { Time.utc(2026, 1, 1) }
  let(:job_class) do
    Class.new(Mankai::Jobs::Job) do
      config.queue = ->(args) { "region_#{args[:region]}" }
      config.priority = 5
      config.concurrency = {key: :account_id, limit: 1}
      config.unique = {by: [:account_id]}
      config.preserve_finished = false
    end
  end

  describe ".envelope_attributes" do
    let(:args) { {account_id: 1, region: "eu"} }

    def attributes(**options, &block)
      job_class.envelope_attributes(
        "jobs.sync", args: args, serialized_args: {"account_id" => 1, "region" => "eu"}, now: now, **options, &block
      )
    end

    it "resolves the job's settings for the arguments" do
      expect(attributes).to include(queue: "region_eu", priority: 5, preserve_finished: false)
      expect(attributes[:concurrency]).to have_attributes(key: "jobs.sync/1", limit: 1)
      expect(attributes[:unique]).to be_a(Mankai::Jobs::Unique::Lock)
    end

    it "takes overrides, and lets the caller rename the queue" do
      expect(attributes(queue: "low", priority: 1) { |name| "staging_#{name}" })
        .to include(queue: "staging_low", priority: 1)
    end
  end

  describe "failure requests" do
    let(:operation) do
      Class.new do
        include Mankai::Jobs::Performable

        def call(**)
          [discard(:gone), retry_later(:busy, wait: 5), snooze(30)].map(&:failure)
        end
      end
    end

    it "builds them without depending on Mankai::Jobs::Job" do
      expect(operation.new.call).to eq([
        described_class::Discard.new(:gone), described_class::Retry.new(:busy, 5), described_class::Snooze.new(30)
      ])
    end

    it "keeps the Job:: names" do
      expect([Mankai::Jobs::Job::Discard, Mankai::Jobs::Job::Retry, Mankai::Jobs::Job::Snooze])
        .to eq([described_class::Discard, described_class::Retry, described_class::Snooze])
    end

    it "rejects non-finite, complex, or negative wait and jitter values" do
      instance = operation.new
      [Float::NAN, Float::INFINITY, -1, Complex(1, 0), "5"].each do |bad|
        expect { instance.snooze(bad) }.to raise_error(ArgumentError)
        expect { instance.retry_later(:busy, wait: bad) }.to raise_error(ArgumentError)
        expect do
          Class.new(Mankai::Jobs::Job) { retry_on RuntimeError, jitter: bad }
        end.to raise_error(ArgumentError)
      end
    end
  end
end
