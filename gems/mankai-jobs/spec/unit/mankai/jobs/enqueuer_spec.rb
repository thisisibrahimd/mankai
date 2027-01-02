# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Enqueuer do
  subject(:enqueuer) { described_class.new(builder: builder, backend: backend) }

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

  describe "re-validation and lock recomputation after callbacks and middleware" do
    let(:unique_limited_job) do
      Class.new(Mankai::Jobs::Job) do
        config.queue = "default"
        config.unique = {by: :account_id, queue: true}
        config.concurrency = {limit: 1, key: :account_id, duration: 60}

        contract do
          required(:account_id).filled(:integer)
        end

        def call(**)
          Success()
        end
      end
    end

    let(:alt_job) do
      Class.new(Mankai::Jobs::Job) do
        config.queue = "alt"
        config.unique = {by: :account_id}

        contract do
          required(:account_id).filled(:integer)
        end

        def call(**)
          Success()
        end
      end
    end

    def build_custom_enqueuer(jobs, middleware: [], queue_prefix: nil, target_backend: backend)
      reg = Mankai::Jobs::Registry::Map.new(jobs)
      b = Mankai::Jobs::EnvelopeBuilder.new(registry: reg, clock: clock, queue_prefix: queue_prefix)
      described_class.new(builder: b, backend: target_backend, middleware: middleware)
    end

    it "recomputes concurrency and unique locks when before_enqueue or middleware mutates args or queue" do
      rewriting_job = Class.new(unique_limited_job) do
        before_enqueue { |env| env.with(args: {"account_id" => 99}) }
      end
      rewrite_queue = ->(env) { env.with(queue: "urgent") }
      custom = build_custom_enqueuer({"jobs.u" => rewriting_job.new}, middleware: [rewrite_queue])
      baseline = build_custom_enqueuer(
        {"jobs.u" => unique_limited_job.new},
        target_backend: Mankai::Jobs::Backends::Memory.new(runner: nil, clock: clock)
      )

      mutated = custom.call("jobs.u", {account_id: 1}).value!
      expected = baseline.call("jobs.u", {account_id: 99}, queue: "urgent").value!

      expect(mutated.args).to eq("account_id" => 99)
      expect(mutated.queue).to eq("urgent")
      expect(mutated.concurrency).to eq(expected.concurrency)
      expect(mutated.unique).to eq(expected.unique)
    end

    it "rejects invalid args, reserved args, unserializable args/metadata, and invalid fields introduced by middleware" do
      cases = [
        [->(env) { env.with(args: {"account_id" => "not-an-int"}) }, :invalid_args],
        [->(env) { env.with(args: {"account_id" => 1, "envelope" => "bad"}) }, :invalid_args],
        [->(env) { env.with(args: {"account_id" => 1, "raw" => "\xFF".b}) }, :unserializable_args],
        [->(env) { env.with(metadata: {"bad" => Object.new}) }, :unserializable_args],
        [->(env) { env.with(job: "jobs.missing") }, :unknown_job],
        [->(env) { env.with(job: "jobs.u".encode(Encoding::UTF_16BE)) }, :unknown_job],
        [->(env) { env.with(job: :"jobs.u") }, :unknown_job],
        [->(env) { env.with(id: "") }, :invalid_options],
        [->(env) { env.with(queue: "") }, :invalid_options],
        [->(env) { env.with(queue: "   ") }, :invalid_options],
        [->(env) { env.with(queue: "\xFF".b) }, :invalid_options],
        [->(env) { env.with(priority: "urgent") }, :invalid_options],
        [->(env) { env.with(scheduled_at: "tomorrow") }, :invalid_options],
        [->(env) { env.with(enqueued_at: nil) }, :invalid_options],
        [->(env) { env.with(enqueued_at: Object.new) }, :invalid_options],
        [->(env) { env.with(attempts: -1) }, :invalid_options],
        [->(env) { env.with(attempts: "0") }, :invalid_options],
        [->(env) { env.with(unique: "bogus") }, :invalid_options],
        [->(env) { env.with(concurrency: "bogus") }, :invalid_options],
        [->(env) { env.with(preserve_finished: "yes") }, :invalid_options]
      ]

      cases.each do |mw, expected_failure|
        custom = build_custom_enqueuer({"jobs.u" => unique_limited_job.new}, middleware: [mw])
        result = custom.call("jobs.u", {account_id: 1})
        expect(result).to be_failure
        expect(result.failure.first).to eq(expected_failure)
      end

      bad_meta_result = build_custom_enqueuer(
        {"jobs.u" => unique_limited_job.new},
        middleware: [->(env) { env.with(metadata: {"bad" => Object.new}) }]
      ).call("jobs.u", {account_id: 1})
      expect(bad_meta_result.failure.last).to include("metadata.bad")
      expect(backend.enqueued).to be_empty
    end

    it "prevents in-place mutation of built metadata, queue, and job from bypassing re-validation" do
      [
        ->(env) { env.metadata["bad"] = Object.new; env },
        ->(env) { env.queue.replace("other"); env },
        ->(env) { env.job.replace("jobs.missing"); env }
      ].each do |mutator|
        custom = build_custom_enqueuer(
          {"jobs.u" => unique_limited_job.new}, middleware: [mutator], queue_prefix: "staging"
        )
        result = custom.call(+"jobs.u", {account_id: 1})
        expect(result.failure.first).to eq(:callback_error)
        expect(result.failure.last).to be_a(FrozenError)
      end
      expect(backend.enqueued).to be_empty
    end

    it "recomputes period-scoped unique locks when enqueued_at changes and honors explicit lock overrides" do
      period_job = Class.new(Mankai::Jobs::Job) do
        config.unique = {by: :account_id, period: 60}
        def call(**)
          Success()
        end
      end
      later = clock.now + 120
      shift_time = ->(env) { env.with(enqueued_at: later) }
      clear_lock = ->(env) { env.with(args: {"account_id" => 99}, unique: nil) }

      shifted = build_custom_enqueuer({"jobs.p" => period_job.new}, middleware: [shift_time])
        .call("jobs.p", {account_id: 1}).value!
      baseline_clock = FakeClock.new(later)
      baseline = described_class.new(
        builder: Mankai::Jobs::EnvelopeBuilder.new(
          registry: Mankai::Jobs::Registry::Map.new("jobs.p" => period_job.new),
          clock: baseline_clock
        ),
        backend: Mankai::Jobs::Backends::Memory.new(runner: nil, clock: baseline_clock)
      ).call("jobs.p", {account_id: 1}).value!

      expect(shifted.unique).to eq(baseline.unique)

      cleared = build_custom_enqueuer({"jobs.p" => period_job.new}, middleware: [clear_lock])
        .call("jobs.p", {account_id: 1}).value!
      expect(cleared.args).to eq("account_id" => 99)
      expect(cleared.unique).to be_nil
    end

    it "re-validates against the new job, recomputes locks, and runs only the new job's after_enqueue" do
      after_log = []
      source_job = Class.new(unique_limited_job) do
        after_enqueue { |env| after_log << [:source, env.job] }
      end
      target_job = Class.new(alt_job) do
        after_enqueue { |env| after_log << [:target, env.job] }
      end
      redirect = ->(env) { env.with(job: "jobs.alt") }
      custom = build_custom_enqueuer(
        {"jobs.u" => source_job.new, "jobs.alt" => target_job.new},
        middleware: [redirect]
      )
      baseline = build_custom_enqueuer(
        {"jobs.alt" => target_job.new},
        target_backend: Mankai::Jobs::Backends::Memory.new(runner: nil, clock: clock)
      )

      envelope = custom.call("jobs.u", {account_id: 5}).value!
      expected = baseline.call("jobs.alt", {account_id: 5}).value!

      expect(envelope.job).to eq("jobs.alt")
      expect(envelope.concurrency).to be_nil
      expect(envelope.unique).to eq(expected.unique)
      expect(after_log).to eq([[:target, "jobs.alt"], [:target, "jobs.alt"]])
    end

    it "applies re-validation and option validation in call_many without enqueuing partial batches" do
      bad_on_second = ->(env) { env.args["account_id"] == 2 ? env.with(args: {"account_id" => "bad"}) : env }
      custom = build_custom_enqueuer({"jobs.u" => unique_limited_job.new}, middleware: [bad_on_second])

      expect(custom.call_many([["jobs.u", {account_id: 1}], ["jobs.u", {account_id: 2}]]).failure.first).to eq(:invalid_args)
      expect(custom.call_many([["jobs.u", {account_id: 1}, "bad"]]).failure.first).to eq(:invalid_options)
      expect(custom.call_many([["jobs.u", {account_id: 1}, {unknown: 1}]]).failure.first).to eq(:invalid_options)
      expect(backend.enqueued).to be_empty
    end

    it "preserves queue_prefix without double-prefixing and rejects prefix-only queues" do
      add_meta = ->(env) { env.with(metadata: {k: "v"}) }
      change_queue = ->(env) { env.with(queue: "urgent") }
      prefix_only = ->(env) { env.with(queue: "staging_") }

      meta_enqueuer = build_custom_enqueuer(
        {"jobs.u" => unique_limited_job.new}, middleware: [add_meta], queue_prefix: "staging"
      )
      queue_enqueuer = build_custom_enqueuer(
        {"jobs.u" => unique_limited_job.new}, middleware: [change_queue], queue_prefix: "staging"
      )
      bad_prefix_enqueuer = build_custom_enqueuer(
        {"jobs.u" => unique_limited_job.new}, middleware: [prefix_only], queue_prefix: "staging"
      )

      meta_env = meta_enqueuer.call("jobs.u", {account_id: 1}).value!
      expect(meta_env.queue).to eq("staging_default")
      expect(meta_env.metadata).to eq("k" => "v")
      expect(queue_enqueuer.call("jobs.u", {account_id: 1}).value!.queue).to eq("staging_urgent")
      expect(bad_prefix_enqueuer.call("jobs.u", {account_id: 1}).failure.first).to eq(:invalid_options)
    end

    it "rejects invalid job key encodings, false options, non-finite numerics, and malformed call_many" do
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)
      utf16 = "jobs.u".encode(Encoding::UTF_16BE)

      ["jobs.u\x00x", invalid_utf8, utf16, "", 123].each do |bad_key|
        expect(enqueuer.call(bad_key).failure.first).to eq(:unknown_job)
      end

      [
        {at: false},
        {wait: false},
        {queue: false},
        {queue: "q\x00x"},
        {queue: invalid_utf8},
        {wait: Float::NAN},
        {wait: Float::INFINITY},
        {wait: -Float::INFINITY},
        {wait: Complex(1, 0)},
        {at: false, wait: 5},
        {priority: "5"},
        {priority: Float::NAN},
        {unknown: 1}
      ].each do |bad_opts|
        expect(enqueuer.call("jobs.welcome", {user_id: 1}, **bad_opts).failure.first).to eq(:invalid_options)
      end

      expect(enqueuer.call_many("not-an-array").failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many({a: 1}).failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many(["not-an-entry"]).failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many([[]]).failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many([["jobs.welcome", {user_id: 1}, nil]]).failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many([["jobs.welcome", {user_id: 1}, {"wait" => 5}]]).failure.first).to eq(:invalid_options)
      expect(enqueuer.call_many([["jobs.welcome", {user_id: 1}, {}, :extra]]).failure.first).to eq(:invalid_options)
    end

    it "returns Failure[:invalid_options] when dynamic queue, priority, unique, or concurrency callables raise or return bad encodings" do
      bad_queue = Class.new(Mankai::Jobs::Job) { config.queue = ->(_) { raise "boom" } }
      bad_priority = Class.new(Mankai::Jobs::Job) { config.priority = ->(_) { raise "boom" } }
      bad_unique = Class.new(Mankai::Jobs::Job) { config.unique = {by: ->(_) { raise "boom" }} }
      bad_concurrency = Class.new(Mankai::Jobs::Job) { config.concurrency = {limit: 1, key: ->(_) { raise "boom" }} }
      utf16_concurrency = Class.new(Mankai::Jobs::Job) do
        config.concurrency = {limit: 1, key: ->(_) { "acct".encode(Encoding::UTF_16BE) }}
      end
      nul_concurrency = Class.new(Mankai::Jobs::Job) do
        config.concurrency = {limit: 1, key: ->(_) { "acct\x001" }}
      end

      custom = build_custom_enqueuer(
        {
          "jobs.q" => bad_queue.new,
          "jobs.p" => bad_priority.new,
          "jobs.u" => bad_unique.new,
          "jobs.c" => bad_concurrency.new,
          "jobs.c16" => utf16_concurrency.new,
          "jobs.cnul" => nul_concurrency.new
        }
      )

      %w[jobs.q jobs.p jobs.u jobs.c jobs.c16 jobs.cnul].each do |key|
        result = custom.call(key)
        expect(result).to be_failure
        expect(result.failure.first).to eq(:invalid_options)
      end
    end

    it "returns Failure[:unknown_job] if registry.fetch raises UnknownJobError during prepare_request" do
      vanishing_registry = Object.new
      calls = 0
      welcome = welcome_job.new
      vanishing_registry.define_singleton_method(:fetch) do |key|
        calls += 1
        raise Mankai::Jobs::UnknownJobError, "#{key} vanished" if calls > 1

        welcome
      end

      builder = Mankai::Jobs::EnvelopeBuilder.new(registry: vanishing_registry, clock: clock)
      custom = described_class.new(builder: builder, backend: backend, logger: null_logger)

      expect(custom.call("jobs.welcome", {user_id: 1}).failure.first).to eq(:unknown_job)
    end
  end
end
