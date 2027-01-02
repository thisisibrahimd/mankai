# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Unique do
  describe Mankai::Jobs::Unique::Locks do
    subject(:locks) { described_class.new }

    let(:envelope) do
      Mankai::Jobs::Envelope.new(
        id: "a", job: "jobs.x", args: {}, queue: "default", priority: 0, scheduled_at: nil, attempts: 0,
        enqueued_at: Time.utc(2026), concurrency: nil, unique: Mankai::Jobs::Unique::Lock.new(key: "k", period: nil)
      )
    end
    let(:other) { envelope.with(id: "b") }

    def outcome(status)
      Mankai::Jobs::Outcome.new(status: status, envelope: envelope, retry_at: (Time.utc(2026) if status == :retry))
    end

    it "keeps the key through a retry, and frees it when the job ends" do
      locks.acquire(envelope)
      locks.finish(envelope, outcome(:retry))
      expect(locks.acquire(other)).to be_a(Mankai::Jobs::Unique::Duplicate)

      locks.finish(envelope, outcome(:succeeded))
      expect(locks.acquire(other)).to be_nil
    end

    it "frees the key on a retry that will not run" do
      locks.acquire(envelope)
      locks.finish(envelope, outcome(:retry), retries: false)
      expect(locks.acquire(other)).to be_nil
    end

    describe "with a period" do
      subject(:locks) { described_class.new(clock: -> { now }) }

      let(:now) { Time.utc(2026, 1, 1, 0, 30) }
      let(:envelope) { super().with(enqueued_at: now, unique: Mankai::Jobs::Unique::Lock.new(key: "k", period: 3600)) }

      it "keeps a succeeded job's key until its period ends, then drops it" do
        locks.acquire(envelope)
        locks.finish(envelope, outcome(:succeeded))
        expect(locks.acquire(other)).to be_a(Mankai::Jobs::Unique::Duplicate)
        expect(locks.size).to eq(1)

        allow(self).to receive(:now).and_return(Time.utc(2026, 1, 1, 1))
        expect(locks.size).to eq(0)
        expect(locks.acquire(other)).to be_nil
      end

      it "frees the key at once when the job fails" do
        locks.acquire(envelope)
        locks.finish(envelope, outcome(:failed))
        expect(locks.size).to eq(0)
      end

      it "does not let a stale expiring entry delete a later active job's lock" do
        locks.acquire(envelope)
        locks.release(envelope, :succeeded)
        locks.release(envelope, :failed)

        expect(locks.acquire(other)).to be_nil
        allow(self).to receive(:now).and_return(Time.utc(2026, 1, 1, 1, 5))

        expect(locks.size).to eq(1)
        expect(locks.acquire(envelope.with(id: "c"))).to be_a(Mankai::Jobs::Unique::Duplicate)
      end
    end
  end

  describe Mankai::Jobs::Unique::Rule do
    def request(args: {}, serialized_args: {}, job_key: "jobs.x", queue: "default", now: Time.utc(2026, 1, 1),
                serializer: Mankai::Jobs::Serializer.default)
      Mankai::Jobs::LockRequest.new(
        job_key: job_key, args: args, serialized_args: serialized_args, queue: queue, now: now, serializer: serializer
      )
    end

    def nest_hash(depth)
      depth.times.reduce(1) { |acc, _| {"a" => acc} }
    end

    it "rejects cyclic serialized_args with SerializationError" do
      cyclic = {}
      cyclic["self"] = cyclic
      rule = described_class.from({})

      expect { rule.lock_for(request(serialized_args: cyclic)) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)
    end

    it "enforces Serializer::MAX_DEPTH on serialized_args" do
      rule = described_class.from({})

      at_limit = nest_hash(Mankai::Jobs::Serializer::MAX_DEPTH)
      expect(rule.lock_for(request(serialized_args: at_limit)).key).to match(/\A[0-9a-f]{64}\z/)

      over_limit = nest_hash(Mankai::Jobs::Serializer::MAX_DEPTH + 1)
      expect { rule.lock_for(request(serialized_args: over_limit)) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
    end

    it "handles shared non-cyclic DAGs deterministically regardless of key order" do
      shared = {"b" => 2, "a" => 1}
      rule = described_class.from(queue: true, period: 3600)

      first = rule.lock_for(request(serialized_args: {"x" => shared, "y" => shared}))
      second = rule.lock_for(request(serialized_args: {"y" => {"a" => 1, "b" => 2}, "x" => shared}))

      expect(first.key).to eq(second.key)
    end

    it "rejects hostile values returned by a :by callable with SerializationError" do
      cyclic = []
      cyclic << cyclic
      too_deep = nest_hash(Mankai::Jobs::Serializer::MAX_DEPTH + 1)
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)

      [cyclic, too_deep, "\xFF".b, invalid_utf8].each do |bad_value|
        rule = described_class.from(by: ->(_args) { bad_value })
        expect { rule.lock_for(request) }.to raise_error(Mankai::Jobs::SerializationError)
      end
    end

    it "raises ConfigurationError when a key in an array :by list is missing" do
      rule = described_class.from(by: %i[account_id kind])

      expect { rule.lock_for(request(serialized_args: {"account_id" => 1})) }
        .to raise_error(Mankai::Jobs::ConfigurationError, /:kind/)
    end

    it "uses the configured custom serializer for :by callables and Testing matchers" do
      require "mankai/jobs/testing"
      token_class = Struct.new(:value)
      token_serializer = Object.new
      token_serializer.define_singleton_method(:key) { "token" }
      token_serializer.define_singleton_method(:match?) { |v| v.is_a?(token_class) }
      token_serializer.define_singleton_method(:dump) { |v| {"v" => v.value} }
      token_serializer.define_singleton_method(:load) { |h| token_class.new(h["v"]) }

      serializer = Mankai::Jobs::Serializer.new([token_serializer])
      job_class = Class.new(Mankai::Jobs::Job) do
        config.unique = {by: ->(args) { args[:token] }}
        define_method(:call) { |token:| Success(token.value) }
      end

      registry = Mankai::Jobs::Registry::Map.new("jobs.tok" => job_class.new)
      builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, serializer: serializer)
      runner = Mankai::Jobs::Runner.new(registry: registry, serializer: serializer)
      backend = Mankai::Jobs::Backends::Memory.new(runner: runner)
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)

      result = enqueuer.call("jobs.tok", {token: token_class.new("abc")})
      expect(result).to be_success

      matcher = Mankai::Jobs::Testing::HaveEnqueuedJob.new("jobs.tok").with(token: token_class.new("abc"))
      expect(matcher.matches?(backend)).to be(true)

      block_matcher = Mankai::Jobs::Testing::EnqueueJob.new("jobs.tok", -> { backend }).with(token: token_class.new("xyz"))
      expect(block_matcher.matches?(-> { enqueuer.call("jobs.tok", {token: token_class.new("xyz")}) })).to be(true)
    end
  end
end
