# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Enqueuer do
  let(:clock) { FakeClock.new }

  let(:welcome_job) do
    Class.new(Mankai::Jobs::Job) do
      config.queue = "mailers"
      config.priority = 5

      contract do
        required(:user_id).filled(:integer)
        optional(:locale).filled(:string)
      end

      def call(**)
        Success()
      end
    end
  end

  let(:limited_job) do
    Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 2, key: :account_id, duration: 60}
      def call(**)
        Success()
      end
    end
  end

  let(:registry) do
    Mankai::Jobs::Registry::Map.new(
      "jobs.welcome" => welcome_job.new,
      "jobs.limited" => limited_job.new,
      "jobs.not_a_job" => Object.new
    )
  end
  let(:builder) { Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock, id_generator: -> { "uuid-1" }) }
  let(:backend) { Mankai::Jobs::Backends::Memory.new(runner: nil, clock: clock) }

  subject(:enqueuer) { described_class.new(builder: builder, backend: backend) }

  it "builds an envelope from the job's settings and pushes it" do
    result = enqueuer.call("jobs.welcome", {user_id: 42})

    expect(result).to be_success
    envelope = result.value!
    expect(envelope).to have_attributes(
      id: "uuid-1", job: "jobs.welcome", args: {"user_id" => 42}, queue: "mailers", priority: 5,
      scheduled_at: nil, attempts: 0, enqueued_at: clock.now, concurrency: nil
    )
    expect(backend.enqueued).to eq([envelope])
  end

  it "lets enqueue options override settings" do
    at = Time.utc(2026, 2, 1)
    envelope = enqueuer.call("jobs.welcome", {user_id: 1}, queue: "low", priority: 1, at: at).value!

    expect(envelope).to have_attributes(queue: "low", priority: 1, scheduled_at: at)
    expect(enqueuer.call("jobs.welcome", {user_id: 1}, wait: 30).value!.scheduled_at).to eq(clock.now + 30)
  end

  it "fails on invalid arguments without pushing" do
    result = enqueuer.call("jobs.welcome", {locale: ""})

    expect(result.failure).to eq([:invalid_args, {user_id: ["is missing"], locale: ["must be filled"]}])
    expect(backend.enqueued).to be_empty
  end

  it "fails on unknown or non-job keys" do
    expect(enqueuer.call("jobs.nope").failure.first).to eq(:unknown_job)
    expect(enqueuer.call("jobs.not_a_job").failure).to eq([:unknown_job,
                                                           %("jobs.not_a_job" resolves to a Object, not a job (include Mankai::Jobs::Performable))])
  end

  it "fails on arguments that are not JSON-safe or not a Hash" do
    expect(enqueuer.call("jobs.limited", {at: Time.now}).failure.first).to eq(:unserializable_args)
    expect(enqueuer.call("jobs.limited", "not-a-hash").failure.first).to eq(:unserializable_args)
    expect(enqueuer.call("jobs.limited", [1, 2]).failure.first).to eq(:unserializable_args)
  end

  it "fails with :invalid_options on non-integer priority or invalid at:/wait:" do
    expect(enqueuer.call("jobs.welcome", {user_id: 1}, priority: "urgent").failure.first).to eq(:invalid_options)
    expect(enqueuer.call("jobs.welcome", {user_id: 1}, priority: false).failure.first).to eq(:invalid_options)
    expect(enqueuer.call("jobs.welcome", {user_id: 1}, at: "tomorrow").failure.first).to eq(:invalid_options)
    expect(enqueuer.call("jobs.welcome", {user_id: 1}, wait: "5s").failure.first).to eq(:invalid_options)
  end

  it "computes the concurrency lock from arguments" do
    envelope = enqueuer.call("jobs.limited", {account_id: 7}).value!

    expect(envelope.concurrency).to eq(
      Mankai::Jobs::Concurrency::Lock.new(key: "jobs.limited/7", limit: 2, duration: 60, on_conflict: :block)
    )
  end

  it "reports backend errors as failures" do
    allow(backend).to receive(:push).and_raise(IOError, "down")

    result = enqueuer.call("jobs.welcome", {user_id: 1})
    expect(result.failure.first).to eq(:backend_error)
    expect(result.failure.last).to be_a(IOError)
  end

  it "turns an error raised by a before_enqueue callback or middleware into a failure, storing nothing" do
    welcome_job.before_enqueue { |_envelope| raise KeyError, "no tenant" }
    result = enqueuer.call("jobs.welcome", {user_id: 1})
    expect(result.failure.first).to eq(:callback_error)
    expect(result.failure.last).to be_a(KeyError)

    failing = described_class.new(builder: builder, backend: backend, middleware: [->(_envelope) { raise IOError }])
    expect(failing.call("jobs.limited", {account_id: 1}).failure.first).to eq(:callback_error)
    expect(backend.enqueued).to be_empty
  end

  it "logs and reports an error raised by after_enqueue, and still succeeds" do
    reports = []
    logger = instance_double(Logger, error: nil)
    welcome_job.after_enqueue { |_envelope| raise KeyError, "late" }
    enqueuer = described_class.new(builder: builder, backend: backend, logger: logger,
      error_reporter: ->(error, **context) { reports << [error.class, context] })

    result = enqueuer.call("jobs.welcome", {user_id: 1})
    expect(result).to be_success
    expect(backend.enqueued).to eq([result.value!])
    expect(reports).to eq([[KeyError, {job: "jobs.welcome", id: "uuid-1", attempts: 0, status: :enqueued}]])
    expect(logger).to have_received(:error)
      .with(/after_enqueue failed job=jobs\.welcome id=uuid-1 error=KeyError message=late/)
  end

  describe "#call_many" do
    it "pushes all envelopes, or nothing if one is invalid" do
      expect(enqueuer.call_many([["jobs.welcome", {user_id: 1}],
                                 ["jobs.welcome", {user_id: 2}, {queue: "x"}]]).value!.size).to eq(2)
      expect(backend.enqueued.map(&:queue)).to eq(%w[mailers x])

      backend.clear
      expect(enqueuer.call_many([["jobs.welcome", {user_id: 1}], ["jobs.welcome", {}]])).to be_failure
      expect(backend.enqueued).to be_empty
    end
  end

  describe "argument serialization and contract validation hardening" do
    it "fails with :unserializable_args on cyclic, overly deep, binary, or invalid UTF-8 arguments" do
      cyclic_array = []
      cyclic_array << cyclic_array
      cyclic_hash = {}
      cyclic_hash["self"] = cyclic_hash
      too_deep = (Mankai::Jobs::Serializer::MAX_DEPTH + 1).times.reduce(1) { |acc, _| {"a" => acc} }
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)

      [
        {account_id: 1, items: cyclic_array},
        cyclic_hash,
        too_deep,
        {account_id: 1, raw: "hello".b},
        {account_id: 1, raw: "\xFF".b},
        {account_id: 1, raw: invalid_utf8},
        {account_id: 1, raw: "hello".encode(Encoding::UTF_16BE)}
      ].each do |bad_args|
        expect(enqueuer.call("jobs.limited", bad_args).failure.first).to eq(:unserializable_args)
      end

      expect(backend.enqueued).to be_empty
    end

    it "snapshots mutable caller strings without freezing them" do
      name = +"Ada"
      envelope = enqueuer.call("jobs.limited", {account_id: 1, name: name}).value!

      expect(name).not_to be_frozen
      name << " Lovelace"
      expect(envelope.args["name"]).to eq("Ada")
      expect(envelope.args["name"]).to be_frozen
    end

    it "preserves JSON-safe values for Dry::Schema.JSON coercions while stripping undeclared keys" do
      stripped_string = Dry::Types["strict.string"].constructor(&:strip)
      default_role = Dry::Types["strict.string"].default("member")

      coercing_job = Class.new(Mankai::Jobs::Job) do
        contract do
          required(:on).filled(:date)
          required(:at).filled(:time)
          required(:dt).filled(:date_time)
          required(:amount).filled(:decimal)
          required(:kind).filled(:symbol)
          required(:flag).value(:bool)
          optional(:note).maybe(:string)
          required(:name).filled(stripped_string)
          optional(:role).filled(default_role)
          required(:meta).hash
          required(:nested).hash do
            required(:due).filled(:date)
            optional(:label).filled(:string)
          end
          required(:items).array(:hash) do
            required(:price).filled(:decimal)
          end
        end

        def call(**)
          Success()
        end
      end

      local_registry = Mankai::Jobs::Registry::Map.new("jobs.coercing" => coercing_job.new)
      local_builder = Mankai::Jobs::EnvelopeBuilder.new(registry: local_registry, clock: clock, id_generator: -> { "id-1" })
      local_enqueuer = described_class.new(builder: local_builder, backend: backend)

      result = local_enqueuer.call(
        "jobs.coercing",
        {
          on: "2027-01-02",
          at: "2027-01-02T03:04:05Z",
          dt: "2027-01-02T03:04:05+02:00",
          amount: "19.99",
          kind: "daily",
          flag: false,
          note: nil,
          name: "  Ada  ",
          meta: {k: "v", count: 2},
          nested: {due: "2027-02-03", secret: "drop"},
          items: [{price: "1.50", unused: true}],
          extra: "drop"
        }
      )

      expect(result).to be_success
      args = result.value!.args
      expect(JSON.parse(JSON.generate(args))).to eq(args)
      expect(args).to eq(
        "on" => "2027-01-02",
        "at" => "2027-01-02T03:04:05Z",
        "dt" => "2027-01-02T03:04:05+02:00",
        "amount" => "19.99",
        "kind" => "daily",
        "flag" => false,
        "note" => nil,
        "name" => "Ada",
        "role" => "member",
        "meta" => {"k" => "v", "count" => 2},
        "nested" => {"due" => "2027-02-03"},
        "items" => [{"price" => "1.50"}]
      )
      expect(args.key?("flag")).to be(true)
      expect(args.key?("note")).to be(true)
    end

    it "fails with :unserializable_args if a schema default introduces an unserializable Ruby object" do
      date_default = Dry::Types["nominal.date"].default { Date.new(2027, 1, 2) }
      defaulting_job = Class.new(Mankai::Jobs::Job) do
        contract do
          optional(:on).filled(date_default)
        end

        def call(**)
          Success()
        end
      end

      local_registry = Mankai::Jobs::Registry::Map.new("jobs.defaulting" => defaulting_job.new)
      local_builder = Mankai::Jobs::EnvelopeBuilder.new(registry: local_registry, clock: clock)
      local_enqueuer = described_class.new(builder: local_builder, backend: backend)

      expect(local_enqueuer.call("jobs.defaulting", {}).failure.first).to eq(:unserializable_args)
      expect(backend.enqueued).to be_empty
    end
  end
end
