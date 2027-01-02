# frozen_string_literal: true

require_relative "spec_helper"

RSpec.describe "Layer 1: Adversarial Inputs & Property-Based Fuzzing" do
  let(:inputs) { Mankai::Hardening::AdversarialInputs }

  describe "mankai-id" do
    it "satisfies seeded round-trip and monotonicity properties across random prefixes and delimiters" do
      rng = inputs.prng(101)
      delimiters = ["_", "-", ".", ":", "", "--"]

      50.times do
        prefix = inputs.random_id_prefix(rng)
        delimiter = delimiters[rng.rand(delimiters.length)]
        type = Mankai::ID::IdType.new(prefix: prefix, delimiter: delimiter)

        ids = Array.new(5) { type.generate }
        expect(ids).to eq(ids.sort)
        expect(ids.uniq.size).to eq(ids.size)

        ids.each do |raw|
          expect(type.valid?(raw)).to be(true)

          parsed = type.parse(raw)
          expect(parsed).to be_success
          expect(parsed.value!.to_s).to eq(raw)
          expect(parsed.value!.prefix).to eq(prefix)
          expect(parsed.value!.delimiter).to eq(delimiter)
          expect(parsed.value!.time).to be_a(Time)

          generic = Mankai::ID.parse(raw, delimiter: delimiter)
          expect(generic).to be_success
          expect(generic.value!).to eq(parsed.value!)
        end
      end
    end

    it "never raises raw encoding or type errors on hostile parse/valid? inputs" do
      type = Mankai::ID::IdType.new(prefix: "usr")
      corpus = inputs.hostile_strings + inputs.wrong_types

      corpus.each do |value|
        result = Mankai::ID.parse(value)
        expect(result).to be_failure, "expected Failure for Mankai::ID.parse(#{value.inspect})"

        typed = type.parse(value)
        expect(typed).to be_failure, "expected Failure for type.parse(#{value.inspect})"
        expect(type.valid?(value)).to be(false)
      end
    end

    it "raises ConfigurationError (never EncodingError/ArgumentError) for hostile prefixes and delimiters" do
      bad_prefixes = inputs.hostile_strings + inputs.wrong_types + ["UPPER", "a_b", "a1", "a" * 64]
      bad_prefixes.each do |prefix|
        expect { Mankai::ID::IdType.new(prefix: prefix) }.to raise_error(Mankai::ID::ConfigurationError),
          "expected ConfigurationError for prefix #{prefix.inspect}"
      end

      bad_delimiters = inputs.wrong_types + inputs.invalid_encoding_strings + [" ", "\t", "\n", "\x00", "123456789"]
      bad_delimiters.each do |delimiter|
        expect { Mankai::ID::IdType.new(prefix: "usr", delimiter: delimiter) }
          .to raise_error(Mankai::ID::ConfigurationError),
            "expected ConfigurationError for delimiter #{delimiter.inspect}"
        expect { Mankai::ID.parse("usr_01ar3n53k00000000000000000", delimiter: delimiter) }
          .to raise_error(Mankai::ID::ConfigurationError)
      end
    end
  end

  describe "mankai-cache" do
    it "rejects cycles, excessive nesting, invalid encodings, and unsupported objects in Cache::Key" do
      expect { Mankai::Cache::Key.expand(inputs.cyclic_array) }.to raise_error(Mankai::Cache::InvalidKeyError)
      expect { Mankai::Cache::Key.expand(inputs.cyclic_hash_value) }.to raise_error(Mankai::Cache::InvalidKeyError)
      expect { Mankai::Cache::Key.expand(inputs.deep_nested_array(70)) }.to raise_error(Mankai::Cache::InvalidKeyError)
      expect { Mankai::Cache::Key.expand(inputs.deep_nested_hash(70)) }.to raise_error(Mankai::Cache::InvalidKeyError)
      expect { Mankai::Cache::Key.expand(Object.new) }.to raise_error(Mankai::Cache::InvalidKeyError)

      expect { Mankai::Cache::Key.version(inputs.cyclic_array) }.to raise_error(Mankai::Cache::InvalidKeyError)
      expect { Mankai::Cache::Key.version(inputs.deep_nested_array(70)) }.to raise_error(Mankai::Cache::InvalidKeyError)

      # Valid acyclic shared DAG must NOT be falsely rejected as a cycle.
      expect(Mankai::Cache::Key.expand(inputs.shared_dag)).to be_a(String)

      inputs.invalid_encoding_strings.select { |s|
        !s.valid_encoding? || s.encoding == Encoding::ASCII_8BIT
      }.each do |bad|
        expect { Mankai::Cache::Key.expand(bad) }.to raise_error(Mankai::Cache::InvalidKeyError),
          "expected InvalidKeyError for key #{bad.inspect}"
      end
    end

    it "round-trips random JSON values through Coder and resists corruption, bombs, and cyclic graphs" do
      rng = inputs.prng(202)
      coder = Mankai::Cache::Coder.new(serializer: :json, compress: true, compress_threshold: 64,
        max_decompressed_size: 4096)

      40.times do
        value = inputs.random_json_value(rng, max_depth: 3)
        expires_at = rng.rand(2).zero? ? nil : 1_700_000_000.0 + rng.rand(1000)
        version = rng.rand(2).zero? ? nil : inputs.random_ascii(rng, 1..16)

        entry = Mankai::Cache::Entry.new(value: value, expires_at: expires_at, version: version)
        encoded = coder.dump(entry)
        decoded = coder.load(encoded)

        expect(decoded).to be_a(Mankai::Cache::Entry)
        expect(decoded.value).to eq(value)
        expect(decoded.expires_at).to eq(expires_at)
        expect(decoded.version).to eq(version)
      end

      # Shared DAG succeeds; cyclic & overly deep graphs fail with SerializationError.
      dag_entry = Mankai::Cache::Entry.new(value: inputs.shared_dag, expires_at: nil, version: nil)
      expect(coder.load(coder.dump(dag_entry)).value).to eq(inputs.shared_dag)
      expect { coder.dump(Mankai::Cache::Entry.new(value: inputs.cyclic_array, expires_at: nil, version: nil)) }
        .to raise_error(Mankai::Cache::SerializationError)
      expect { coder.dump(Mankai::Cache::Entry.new(value: inputs.cyclic_hash_value, expires_at: nil, version: nil)) }
        .to raise_error(Mankai::Cache::SerializationError)
      expect { coder.dump(Mankai::Cache::Entry.new(value: inputs.deep_nested_array(105), expires_at: nil, version: nil)) }
        .to raise_error(Mankai::Cache::SerializationError)

      # Decompression bomb exceeds max_decompressed_size and returns nil (cache miss), never OOM.
      big_json = JSON.generate("a" * 20_000)
      bomb_payload = Zlib::Deflate.deflate(big_json)
      bomb_frame = [Mankai::Cache::Coder::FORMAT, Mankai::Cache::Coder::COMPRESSED, 0.0, 0]
        .pack(Mankai::Cache::Coder::HEADER) << bomb_payload
      expect(coder.load(bomb_frame)).to be_nil

      # Random corrupted bytes never raise unhandled errors from Coder#load.
      50.times do
        garbage = rng.bytes(rng.rand(0..128))
        expect(coder.load(garbage)).to be_nil
      end
    end

    it "rejects hostile numeric options on Stores::Memory and Coder" do
      non_positive_integers = inputs.hostile_numerics - [10**400]
      non_positive_integers.each do |bad|
        expect { Mankai::Cache::Stores::Memory.new(size: bad) }.to raise_error(ArgumentError),
          "expected ArgumentError for Memory.new(size: #{bad.inspect})"
        expect { Mankai::Cache::Coder.new(max_decompressed_size: bad) }
          .to raise_error(Mankai::Cache::ConfigurationError),
            "expected ConfigurationError for Coder.new(max_decompressed_size: #{bad.inspect})"
      end

      (non_positive_integers - [0]).each do |bad|
        expect { Mankai::Cache::Coder.new(compress_threshold: bad) }
          .to raise_error(Mankai::Cache::ConfigurationError),
            "expected ConfigurationError for Coder.new(compress_threshold: #{bad.inspect})"
      end
    end
  end

  describe "mankai-jobs" do
    it "round-trips random JSON args and rejects cycles, excessive depth, reserved tags, and bad encodings" do
      rng = inputs.prng(303)
      serializer = Mankai::Jobs::Serializer.default

      40.times do
        payload = {"a" => inputs.random_json_value(rng, max_depth: 3), "n" => rng.rand(100)}
        dumped = serializer.dump(payload)
        encoded = JSON.generate(dumped)
        decoded = serializer.load(JSON.parse(encoded))
        expect(decoded).to eq(payload)
      end

      # Shared DAG is allowed.
      expect(serializer.dump(inputs.shared_dag)).to eq(inputs.shared_dag)

      # Cycles and depth > MAX_DEPTH fail with SerializationError.
      expect { serializer.dump({"c" => inputs.cyclic_array}) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { serializer.dump(inputs.cyclic_hash_value) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { serializer.dump({"d" => inputs.deep_nested_array(70)}) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { serializer.dump(inputs.deep_nested_hash(70)) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { serializer.dump({"_mankai_jobs" => "evil"}) }.to raise_error(Mankai::Jobs::SerializationError)

      # Invalid encodings and non-Hash top-level args fail with SerializationError.
      inputs.invalid_encoding_strings.each do |bad|
        expect { serializer.dump({"k" => bad}) }.to raise_error(Mankai::Jobs::SerializationError),
          "expected SerializationError for value #{bad.inspect}"
      end

      inputs.wrong_types.reject { |v| v.is_a?(Hash) }.each do |bad|
        expect { serializer.dump(bad) }.to raise_error(Mankai::Jobs::SerializationError)
      end
    end

    it "validates Backoff and TimeLimit against hostile numerics and overflow attempts" do
      # Extreme attempt counts saturate cleanly at MAX_DELAY instead of raising FloatDomainError.
      expect(Mankai::Jobs::Backoff.delay(:polynomial, 10_000)).to eq(Mankai::Jobs::Backoff::MAX_DELAY)
      expect(Mankai::Jobs::Backoff.delay(:exponential, 10_000)).to eq(Mankai::Jobs::Backoff::MAX_DELAY)

      bad_delays = inputs.hostile_numerics - [0, -0.0]
      bad_delays.each do |bad|
        expect { Mankai::Jobs::Backoff.validate!(bad) }.to raise_error(Mankai::Jobs::ConfigurationError),
          "expected ConfigurationError for Backoff.validate!(#{bad.inspect})"
        expect { Mankai::Jobs::Backoff.delay(->(_) { bad }, 1) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end

      (inputs.hostile_numerics - [nil]).each do |bad|
        expect { Mankai::Jobs::TimeLimit.new(bad) }.to raise_error(Mankai::Jobs::ConfigurationError),
          "expected ConfigurationError for TimeLimit.new(#{bad.inspect})"
      end
    end

    it "rejects hostile shapes and keys in Recurring.build without raising raw errors" do
      (inputs.wrong_types - [nil, {}]).each do |bad_root|
        expect { Mankai::Jobs::Recurring.build(bad_root) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end

      bad_keys = ["", "   ", "a\x00b", nil, 123] + inputs.invalid_encoding_strings
      bad_keys.each do |bad_key|
        expect { Mankai::Jobs::Recurring.build({bad_key => {job: "jobs.ping", schedule: "every minute"}}) }
          .to raise_error(Mankai::Jobs::ConfigurationError),
            "expected ConfigurationError for recurring key #{bad_key.inspect}"
      end

      # Malformed definitions (non-Hash, missing schedule, false values) all raise ConfigurationError.
      [nil, false, "every minute", {}, {job: false, schedule: false}].each do |bad_def|
        expect { Mankai::Jobs::Recurring.build({"ping" => bad_def}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end
  end

  describe "mankai-sockets" do
    let(:secret) { "a" * 32 }

    it "round-trips valid tokens and rejects tampered, expired, and hostile-encoding tokens" do
      rng = inputs.prng(404)
      now = Time.utc(2027, 1, 2, 12, 0, 0)
      tokens = Mankai::Sockets::Tokens.new(secret: secret, clock: -> { now })

      30.times do
        sub = inputs.random_ascii(rng, 1..24)
        token = tokens.issue(sub, expires_in: 60)
        expect(tokens.verify(token)).to eq(Dry::Monads::Success(sub))

        # Flipping a byte in payload or signature always yields Failure(:invalid).
        chars = token.chars
        idx = rng.rand(chars.length)
        chars[idx] = chars[idx] == "a" ? "b" : "a"
        tampered = chars.join
        expect(tokens.verify(tampered)).to eq(Dry::Monads::Failure(:invalid)) unless tampered == token
      end

      (inputs.hostile_strings + inputs.wrong_types).each do |bad|
        expect(tokens.verify(bad)).to eq(Dry::Monads::Failure(:invalid)),
          "expected Failure(:invalid) for token #{bad.inspect}"
      end
    end

    it "never raises on hostile inbound frames in Protocol.decode, including false/null bypasses" do
      hostile_frames = inputs.hostile_strings + inputs.wrong_types + [
        "{}",
        "[]",
        "null",
        '{"type":null}',
        '{"type":false}',
        '{"type":"subscribe","id":"1","channel":"chat","params":false}',
        '{"type":"subscribe","id":"1","channel":"chat","params":null}',
        '{"type":"subscribe","id":"1","channel":"chat","extra":1}',
        '{"type":"action","id":"1","name":"say","data":false}',
        '{"type":"action","id":"1","name":"say","data":null}',
        '{"type":"action","id":"1","name":"say","ref":false}',
        '{"type":"hello","token":false}',
        '{"type":"hello","token":""}',
        '{"type":"ping","extra":true}',
        JSON.generate(type: "hello", token: "x" * 3000)
      ]

      hostile_frames.each do |frame|
        result = Mankai::Sockets::Protocol.decode(frame)
        expect(result).to be_failure, "expected Protocol.decode to reject #{frame.inspect}"
      end
    end
  end

  describe "SQL options and identifier validation" do
    it "rejects hostile options in Jobs::SQL::Options without leaking NoMethodError/EncodingError" do
      (inputs.wrong_types - [{}]).each do |bad_root|
        expect { Mankai::Jobs::SQL::Options.call(bad_root) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end

      hostile_option_hashes = [
        {table_prefix: "jobs_; DROP TABLE users;--"},
        {table_prefix: "123_jobs_"},
        {table_prefix: "\xC3\x28".dup.force_encoding(Encoding::UTF_8)},
        {table_prefix: "jobs_".encode(Encoding::UTF_16BE)},
        {workers: [nil]},
        {workers: [{threads: false}]},
        {workers: [{polling_interval: Float::NAN}]},
        {workers: [{polling_interval: Float::INFINITY}]},
        {dispatchers: [{polling_interval: -1.0}]},
        {hooks: {bad_hook: ->(_) {}}},
        {hooks: {"\xC3\x28".dup.force_encoding(Encoding::UTF_8) => ->(_) {}}},
        {retention: {"\xC3\x28".dup.force_encoding(Encoding::UTF_8) => 60}},
        {retention: {"*" => Float::INFINITY}},
        {hung_after: Float::NAN},
        {hung_after: Complex(1, 0)},
        {hung_grace: 0}
      ]

      hostile_option_hashes.each do |opts|
        expect { Mankai::Jobs::SQL::Options.call(opts) }.to raise_error(Mankai::Jobs::ConfigurationError),
          "expected ConfigurationError for Jobs::SQL::Options.call(#{opts.inspect})"
      end
    end

    it "rejects hostile options in Sockets::SQL::Options without leaking raw errors" do
      (inputs.wrong_types - [{}]).each do |bad_root|
        expect { Mankai::Sockets::SQL::Options.call(bad_root) }.to raise_error(Mankai::Sockets::ConfigurationError),
          "expected ConfigurationError for Sockets::SQL::Options.call(#{bad_root.inspect})"
      end

      hostile_option_hashes = [
        {nil => 1},
        {"\xC3\x28".dup.force_encoding(Encoding::UTF_8) => 1},
        {"table".encode(Encoding::UTF_16BE) => 1},
        {table: "sockets; DROP TABLE x"},
        {table: "123bad"},
        {table: "\xC3\x28".dup.force_encoding(Encoding::UTF_8)},
        {table: "sockets_messages".encode(Encoding::UTF_16BE)},
        {polling_interval: Float::NAN},
        {polling_interval: Float::INFINITY},
        {polling_interval: 10**400},
        {polling_interval: -1},
        {late_commit_window: Float::INFINITY},
        {late_commit_window: 0},
        {batch_size: false},
        {retention: -5},
        {unknown_key: 1}
      ]

      hostile_option_hashes.each do |opts|
        expect { Mankai::Sockets::SQL::Options.call(opts) }.to raise_error(Mankai::Sockets::ConfigurationError),
          "expected ConfigurationError for Sockets::SQL::Options.call(#{opts.inspect})"
      end
    end
  end
end
