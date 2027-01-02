# frozen_string_literal: true

module Mankai
  # Deterministic hardening and adversarial test harnesses. Kept strictly separate from
  # `tools/principles/` static analysis.
  module Hardening
    # Seeded deterministic PRNG and hostile input corpora used across property-based fuzzing
    # and adversarial boundary specs.
    module AdversarialInputs
      # Deterministic seed: honors HARDENING_SEED when set, otherwise falls back to RSpec's seed
      # so every CI/local run can be replayed with `HARDENING_SEED=...`.
      def self.seed
        raw = ENV.fetch("HARDENING_SEED", "")
        return Integer(raw, 10) unless raw.empty?

        defined?(RSpec) && RSpec.configuration.seed ? RSpec.configuration.seed : 42
      end

      # Step count for stateful model-based suites. Override with `HARDENING_STEPS=500` for deeper
      # nightly or local runs.
      def self.steps(default = 80)
        raw = ENV.fetch("HARDENING_STEPS", "")
        return default if raw.empty?

        Integer(raw, 10)
      end

      def self.prng(salt = 0)
        Random.new(seed ^ salt)
      end

      # Strings designed to trigger encoding errors, NUL-byte truncation, whitespace bypasses,
      # glob/LIKE metacharacter bugs, path traversal, and oversized payload paths.
      def self.hostile_strings
        [
          "",
          " ",
          "\t\n\r",
          "a\x00b",
          "\x00",
          "...",
          "../etc/passwd",
          "app[1]*?{a,b}",
          "%_\\'",
          "\xC3\x28".dup.force_encoding(Encoding::UTF_8),
          "\xFF\xFE".b,
          "hello".encode(Encoding::UTF_16BE),
          "hello".encode(Encoding::UTF_16LE),
          "hello".encode(Encoding::UTF_32BE),
          "héllo".encode(Encoding::ISO_8859_1),
          "x" * 70_000
        ]
      end

      # Strings specifically invalid as UTF-8 / ASCII identifiers.
      def self.invalid_encoding_strings
        [
          "\xC3\x28".dup.force_encoding(Encoding::UTF_8),
          "\xFF\xFE".b,
          "abc".encode(Encoding::UTF_16BE),
          "abc".encode(Encoding::UTF_16LE),
          "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)
        ]
      end

      # Non-positive, non-finite, complex, extreme, and wrong-typed numeric inputs.
      def self.hostile_numerics
        [
          nil,
          false,
          true,
          "",
          "5",
          :five,
          0,
          -1,
          -0.0,
          Float::NAN,
          Float::INFINITY,
          -Float::INFINITY,
          Complex(1, 0),
          Complex(1, 2),
          Rational(-1, 2),
          10**400,
          {},
          []
        ]
      end

      # Non-String / wrong-type scalar values for testing strict type guards.
      def self.wrong_types
        [nil, false, true, 0, 123, 1.5, :sym, [], {}, Object.new]
      end

      # Cyclic and excessively deep object graphs, plus valid shared DAGs.
      def self.cyclic_array
        arr = []
        arr << arr
        arr
      end

      def self.cyclic_hash_value
        hash = {}
        hash["self"] = hash
        hash
      end

      def self.cyclic_hash_key
        hash = {}
        hash[hash] = "v"
        hash
      end

      def self.deep_nested_array(depth = 70)
        value = "leaf"
        depth.times { value = [value] }
        value
      end

      def self.deep_nested_hash(depth = 70)
        value = "leaf"
        depth.times { |index| value = {"k#{index}" => value} }
        value
      end

      # Valid acyclic shared DAG: the same Array/Hash referenced multiple times at shallow depth
      # must NOT be falsely rejected as a cycle.
      def self.shared_dag
        shared = {"id" => 1, "tags" => %w[a b]}
        {"left" => shared, "right" => shared, "list" => [shared, shared]}
      end

      # Generates a deterministic random ASCII string of length in `range`.
      def self.random_ascii(rng, range = 1..24, alphabet: "abcdefghijklmnopqrstuvwxyz0123456789_-.")
        len = rng.rand(range)
        Array.new(len) { alphabet[rng.rand(alphabet.length)] }.join
      end

      # Generates a deterministic random lowercase ASCII prefix suitable for Mankai::ID.
      def self.random_id_prefix(rng)
        alphabet = "abcdefghijklmnopqrstuvwxyz"
        len = rng.rand(1..16)
        Array.new(len) { alphabet[rng.rand(alphabet.length)] }.join
      end

      # Generates a deterministic random JSON-safe value up to `max_depth`.
      def self.random_json_value(rng, max_depth: 3)
        return random_scalar(rng) if max_depth <= 0

        case rng.rand(6)
        when 0..3
          random_scalar(rng)
        when 4
          Array.new(rng.rand(0..4)) { random_json_value(rng, max_depth: max_depth - 1) }
        else
          size = rng.rand(0..4)
          size.times.with_object({}) do |_, acc|
            acc[random_ascii(rng, 1..8)] = random_json_value(rng, max_depth: max_depth - 1)
          end
        end
      end

      def self.random_scalar(rng)
        case rng.rand(6)
        when 0 then nil
        when 1 then true
        when 2 then false
        when 3 then rng.rand(-10_000..10_000)
        when 4 then (rng.rand * 1000).round(4)
        else random_ascii(rng, 0..32)
        end
      end
    end
  end
end
