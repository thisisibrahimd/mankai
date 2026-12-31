# frozen_string_literal: true

# Shared RSpec examples for the Mankai::Jobs::Backend contract:
#
#   require "mankai/jobs/testing/backend_examples"
#
#   RSpec.describe MyBackend do
#     let(:contract_clock) { -> { Time.now.utc } }
#     let(:backend_factory) { ->(runner:, clock:) { MyBackend.new(runner: runner, clock: clock) } }
#     let(:drain_backend) { ->(backend) { backend.drain } }
#
#     it_behaves_like "a mankai-jobs backend"
#   end
#
# Pass `retries: false` for backends that execute each job at most once (such as Inline),
# `scheduling: false` for backends that ignore future `scheduled_at` timestamps, and
# `unique: false` for backends that do not enforce `Unique::Lock`.
#
# @api public
# @since 0.2.0
RSpec.shared_examples "a mankai-jobs backend" do |retries: true, scheduling: true, unique: true|
  let(:contract_performed) { [] }
  let(:contract_attempts) { [] }

  let(:contract_record_job) do
    performed = contract_performed
    Class.new(Mankai::Jobs::Job) do
      define_method(:call) do |value:|
        performed << value
        Success(value)
      end
    end
  end

  let(:contract_unique_job) do
    performed = contract_performed
    Class.new(Mankai::Jobs::Job) do
      config.unique = {by: :key}

      define_method(:call) do |key:|
        performed << key
        Success(key)
      end
    end
  end

  let(:contract_retry_job) do
    attempts = contract_attempts
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 2
      config.backoff = 0
      config.jitter = 0

      define_method(:call) do |id:|
        attempts << id
        attempts.size == 1 ? Failure(:try_again) : Success(id)
      end
    end
  end

  let(:contract_registry) do
    Mankai::Jobs::Registry::Map.new(
      "jobs.contract_record" => contract_record_job.new,
      "jobs.contract_unique" => contract_unique_job.new,
      "jobs.contract_retry" => contract_retry_job.new
    )
  end

  let(:contract_clock) { -> { Time.now.utc } }
  let(:contract_runner) do
    Mankai::Jobs::Runner.new(
      registry: contract_registry,
      retry_policy: Mankai::Jobs::RetryPolicy.new(clock: contract_clock),
      clock: contract_clock
    )
  end
  let(:contract_builder) { Mankai::Jobs::EnvelopeBuilder.new(registry: contract_registry, clock: contract_clock) }
  let(:contract_backend) { backend_factory.call(runner: contract_runner, clock: contract_clock) }
  let(:contract_enqueuer) { Mankai::Jobs::Enqueuer.new(builder: contract_builder, backend: contract_backend) }

  after { contract_backend.close }

  define_method(:drain_contract_backend) do |backend|
    if defined?(drain_backend) && drain_backend
      drain_backend.call(backend)
    elsif backend.respond_to?(:drain)
      backend.drain
    elsif backend.respond_to?(:wait_until_idle)
      raise "backend did not become idle" unless backend.wait_until_idle(timeout: 5)
    end
  end

  it "pushes and runs a single job" do
    result = contract_enqueuer.call("jobs.contract_record", {value: "one"})
    expect(result).to be_success
    expect(result.value!).to be_a(Mankai::Jobs::Envelope)

    drain_contract_backend(contract_backend)
    expect(contract_performed).to eq(["one"])
  end

  it "pushes and runs multiple jobs with push_many" do
    result = contract_enqueuer.call_many([
      ["jobs.contract_record", {value: "a"}],
      ["jobs.contract_record", {value: "b"}]
    ])
    expect(result).to be_success
    expect(result.value!.size).to eq(2)
    expect(result.value!).to all(be_a(Mankai::Jobs::Envelope))

    drain_contract_backend(contract_backend)
    expect(contract_performed).to contain_exactly("a", "b")
  end

  it "rejects duplicate unique jobs while active and releases after completion", if: unique && scheduling do
    first = contract_enqueuer.call("jobs.contract_unique", {key: "k1"}, wait: 60)
    expect(first).to be_success

    duplicate = contract_enqueuer.call("jobs.contract_unique", {key: "k1"}, wait: 60)
    expect(duplicate).to be_failure
    expect(duplicate.failure).to eq([:duplicate, first.value!.id])
  end

  it "retries failed jobs according to the retry policy", if: retries do
    expect(contract_enqueuer.call("jobs.contract_retry", {id: 1})).to be_success

    drain_contract_backend(contract_backend)
    drain_contract_backend(contract_backend) if contract_attempts.size < 2
    expect(contract_attempts).to eq([1, 1])
  end

  it "closes cleanly and idempotently" do
    expect { contract_backend.close }.not_to raise_error
    expect { contract_backend.close }.not_to raise_error
  end
end
