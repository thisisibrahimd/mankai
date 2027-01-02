# frozen_string_literal: true

require "open3"
require "rbconfig"

RSpec.describe Mankai::Jobs::Serializer do
  def nest_hash(depth, leaf = 1)
    depth.times.reduce(leaf) { |acc, _| {"a" => acc} }
  end

  def nest_array_in_hash(depth, leaf = 1)
    inner = (depth - 1).times.reduce(leaf) { |acc, _| [acc] }
    {"a" => inner}
  end

  it "stringifies keys deeply and keeps JSON values" do
    expect(described_class.dump(id: 1, tags: ["a", {b: nil}], ok: true, ratio: 0.5))
      .to eq("id" => 1, "tags" => ["a", {"b" => nil}], "ok" => true, "ratio" => 0.5)
  end

  it "rejects values that do not round-trip, naming the path" do
    expect { described_class.dump(user: {created_at: Time.now}) }
      .to raise_error(Mankai::Jobs::SerializationError, /args\.user\.created_at is a Time/)
  end

  it "rejects symbol values, non-finite floats, and non-string/symbol keys" do
    expect { described_class.dump(kind: :daily) }.to raise_error(Mankai::Jobs::SerializationError, /Symbol/)
    expect { described_class.dump(x: Float::NAN) }.to raise_error(Mankai::Jobs::SerializationError, /finite/)
    expect { described_class.dump(x: Float::INFINITY) }.to raise_error(Mankai::Jobs::SerializationError, /finite/)
    expect { described_class.dump(1 => "a") }.to raise_error(Mankai::Jobs::SerializationError, /Integer key/)
  end

  it "requires a Hash" do
    expect { described_class.dump([1]) }.to raise_error(Mankai::Jobs::SerializationError, /must be a Hash/)
  end

  it "round-trips through JSON" do
    expect(described_class.decode(described_class.encode(a: [1, "x"]))).to eq("a" => [1, "x"])
  end

  it "does not freeze the caller's serializers array in place" do
    list = [Mankai::Jobs::Serializers::Date]
    serializer = described_class.new(list)

    expect(list).not_to be_frozen
    expect(serializer.serializers).to be_frozen
  end

  describe "cycle detection and shared references" do
    it "rejects self-referential arrays and hashes in dump and dump_value" do
      cyclic_array = []
      cyclic_array << cyclic_array
      expect { described_class.dump(items: cyclic_array) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)
      expect { described_class.default.dump_value(cyclic_array) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)

      cyclic_hash = {}
      cyclic_hash["self"] = cyclic_hash
      expect { described_class.dump(cyclic_hash) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)
    end

    it "rejects mutual cycles between containers" do
      first = {}
      second = {first: first}
      first[:second] = second

      expect { described_class.dump(first) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)
    end

    it "rejects cyclic structures in load" do
      cyclic_hash = {}
      cyclic_hash["self"] = cyclic_hash
      expect { described_class.default.load(cyclic_hash) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)

      cyclic_array = []
      cyclic_array << cyclic_array
      expect { described_class.default.load(cyclic_array) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)
    end

    it "allows shared non-cyclic DAG references in dump, encode, and load" do
      shared_hash = {a: 1}
      dumped_hashes = described_class.dump(x: shared_hash, y: shared_hash)
      expect(dumped_hashes).to eq("x" => {"a" => 1}, "y" => {"a" => 1})
      expect(dumped_hashes["x"]).to be_frozen
      expect(dumped_hashes["y"]).to be_frozen
      expect(dumped_hashes["x"]).not_to equal(dumped_hashes["y"])

      shared_array = [1, 2]
      diamond = {arr: [shared_array, shared_array], again: shared_array, nested: [shared_hash, shared_hash]}
      dumped_diamond = described_class.dump(diamond)
      expect(dumped_diamond).to eq(
        "arr" => [[1, 2], [1, 2]], "again" => [1, 2], "nested" => [{"a" => 1}, {"a" => 1}]
      )
      expect(described_class.decode(described_class.encode(diamond))).to eq(dumped_diamond)

      shared_stored = {"a" => 1}
      expect(described_class.default.load({"x" => shared_stored, "y" => shared_stored}))
        .to eq("x" => {"a" => 1}, "y" => {"a" => 1})
    end
  end

  describe "nesting depth limits" do
    it "allows nesting up to MAX_DEPTH in dump, encode, and load" do
      max_hash = nest_hash(described_class::MAX_DEPTH)
      dumped_hash = described_class.dump(max_hash)
      expect(dumped_hash).to eq(max_hash)
      expect(described_class.decode(described_class.encode(max_hash))).to eq(max_hash)
      expect(described_class.default.load(dumped_hash)).to eq(max_hash)

      max_array = nest_array_in_hash(described_class::MAX_DEPTH)
      dumped_array = described_class.dump(max_array)
      expect(dumped_array).to eq(max_array)
      expect(described_class.decode(described_class.encode(max_array))).to eq(max_array)
      expect(described_class.default.load(dumped_array)).to eq(max_array)
    end

    it "rejects nesting beyond MAX_DEPTH in dump, dump_value, and load" do
      too_deep_hash = nest_hash(described_class::MAX_DEPTH + 1)
      expect { described_class.dump(too_deep_hash) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
      expect { described_class.default.dump_value(too_deep_hash) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
      expect { described_class.default.load(too_deep_hash) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)

      too_deep_array = nest_array_in_hash(described_class::MAX_DEPTH + 1)
      expect { described_class.dump(too_deep_array) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
      expect { described_class.default.load(too_deep_array) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
    end

    it "rejects very deep nesting without SystemStackError" do
      very_deep = nest_hash(20_000)
      expect { described_class.dump(very_deep) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)
    end
  end

  describe "string encoding validation and immutability" do
    it "rejects binary, invalid UTF-8, invalid US-ASCII, and non-UTF-8 string values" do
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)
      invalid_ascii = "\xFF".dup.force_encoding(Encoding::US_ASCII)
      iso_string = "caf\xE9".dup.force_encoding(Encoding::ISO_8859_1)

      expect { described_class.dump(bin: "\xFF\xFE".b) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.bin.*ASCII-8BIT/)
      expect { described_class.dump(bin: "hello".b) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.bin.*ASCII-8BIT/)
      expect { described_class.dump(bin: +"hello".b) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.bin.*ASCII-8BIT/)
      expect { described_class.dump(nested: {bad: invalid_utf8}) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.nested\.bad.*not valid UTF-8/)
      expect { described_class.dump(items: [invalid_ascii]) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.items\[0\].*not valid US-ASCII/)
      expect { described_class.dump(utf16: "hello".encode(Encoding::UTF_16BE)) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.utf16.*UTF-16BE/)
      expect { described_class.dump(latin: iso_string) }
        .to raise_error(Mankai::Jobs::SerializationError, /args\.latin.*ISO-8859-1/)
    end

    it "rejects binary, invalid UTF-8, and non-UTF-8 hash keys including binary symbols" do
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)

      expect { described_class.dump("key".b => 1) }
        .to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { described_class.dump("\xFF".b => 1) }
        .to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { described_class.dump("\xFF".b.to_sym => 1) }
        .to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { described_class.dump(invalid_utf8 => 1) }
        .to raise_error(Mankai::Jobs::SerializationError, /not valid UTF-8/)
      expect { described_class.dump("key".encode(Encoding::UTF_16BE) => 1) }
        .to raise_error(Mankai::Jobs::SerializationError, /UTF-16BE/)
    end

    it "accepts valid US-ASCII and UTF-8 strings, normalizing to plain frozen UTF-8" do
      mutable_ascii = +"hello".encode(Encoding::US_ASCII)
      frozen_ascii = "world".encode(Encoding::US_ASCII).freeze
      subclass = Class.new(String)
      sub_str = subclass.new("sub").freeze

      dumped = described_class.dump(
        "k".encode(Encoding::US_ASCII) => mutable_ascii,
        frozen: frozen_ascii,
        sub: sub_str,
        unicode: "naïve ✓ 日本語",
        nul: "a\x00b"
      )

      expect(mutable_ascii).not_to be_frozen
      expect(dumped["k"]).to eq("hello")
      expect(dumped["k"].encoding).to eq(Encoding::UTF_8)
      expect(dumped["k"]).to be_frozen
      expect(dumped["frozen"].encoding).to eq(Encoding::UTF_8)
      expect(dumped["sub"].class).to eq(String)
      expect(dumped["sub"]).to be_frozen
      expect(dumped["unicode"]).to eq("naïve ✓ 日本語")
      expect(dumped["nul"]).to eq("a\x00b")
      expect(JSON.parse(JSON.generate(dumped))).to eq(dumped)
    end

    it "copies and freezes dumped strings and containers without freezing caller objects" do
      str = +"hello"
      ascii = +"world".encode(Encoding::US_ASCII)
      key = +"title"
      nested_str = +"inner"
      arr = [nested_str]
      nested_hash = {key => nested_str}
      args = {text: str, ascii: ascii, list: arr, nested: nested_hash}

      dumped = described_class.dump(args)

      expect([str, ascii, key, nested_str, arr, nested_hash, args]).to all(satisfy { |obj| !obj.frozen? })
      expect([dumped, dumped["text"], dumped["ascii"], dumped["list"], dumped["list"].first,
              dumped["nested"], dumped["nested"]["title"]]).to all(be_frozen)

      str << " mutated"
      ascii << "!"
      key << "_changed"
      nested_str << "_changed"
      arr << "extra"
      nested_hash["added"] = true
      args[:extra] = 1

      expect(dumped).to eq("text" => "hello", "ascii" => "world", "list" => ["inner"], "nested" => {"title" => "inner"})
    end
  end

  describe "custom serializers and tagged payloads" do
    let(:box_class) { Struct.new(:value) }

    def custom_serializer(key: "box", dump: ->(obj) { obj.value }, load: ->(raw) { box_class.new(raw) },
                          match: ->(obj) { obj.is_a?(box_class) })
      Struct.new(:key, :matcher, :dumper, :loader) do
        def match?(value)
          matcher.call(value)
        end

        def dump(value)
          dumper.call(value)
        end

        def load(value)
          loader.call(value)
        end
      end.new(key, match, dump, load)
    end

    it "validates custom serializer dump output against JSON, encoding, cycle, depth, and reserved tag rules" do
      serializer = described_class.new([custom_serializer])

      expect { serializer.dump(v: box_class.new(Object.new)) }
        .to raise_error(Mankai::Jobs::SerializationError, /does not round-trip/)
      expect { serializer.dump(v: box_class.new("\xFF".b)) }
        .to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { serializer.dump(v: box_class.new("\xC3\x28".dup.force_encoding(Encoding::UTF_8))) }
        .to raise_error(Mankai::Jobs::SerializationError, /not valid UTF-8/)
      expect { serializer.dump(v: box_class.new(Float::NAN)) }
        .to raise_error(Mankai::Jobs::SerializationError, /finite/)
      expect { serializer.dump(v: box_class.new({"_mankai_jobs" => "nested"})) }
        .to raise_error(Mankai::Jobs::SerializationError, /reserved key/)

      cyclic = []
      cyclic << cyclic
      expect { serializer.dump(v: box_class.new(cyclic)) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)

      too_deep = nest_hash(described_class::MAX_DEPTH)
      expect { serializer.dump(v: box_class.new(too_deep)) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)

      self_returning = described_class.new([custom_serializer(dump: ->(obj) { obj })])
      expect { self_returning.dump(v: box_class.new("x")) }
        .to raise_error(Mankai::Jobs::SerializationError, /does not round-trip/)
    end

    it "copies and freezes mutable strings returned by a custom serializer" do
      buffer = +"payload"
      serializer = described_class.new([custom_serializer(dump: ->(_) { buffer })])

      dumped = serializer.dump(v: box_class.new(nil))
      expect(buffer).not_to be_frozen
      expect(dumped["v"]["value"]).to be_frozen
      buffer << " mutated"
      expect(dumped["v"]["value"]).to eq("payload")
    end

    it "wraps custom serializer match?, dump, and load errors in SerializationError preserving cause" do
      failing_match = described_class.new([custom_serializer(match: ->(_) { raise KeyError, "bad match" })])
      expect { failing_match.dump(v: box_class.new(1)) }.to raise_error(Mankai::Jobs::SerializationError) do |error|
        expect(error.cause).to be_a(KeyError)
      end

      failing_dump = described_class.new([custom_serializer(dump: ->(_) { raise ArgumentError, "bad dump" })])
      expect { failing_dump.dump(v: box_class.new(1)) }.to raise_error(Mankai::Jobs::SerializationError) do |error|
        expect(error.cause).to be_a(ArgumentError)
      end

      failing_load = described_class.new([custom_serializer(load: ->(_) { raise RangeError, "corrupt" })])
      expect { failing_load.load({"_mankai_jobs" => "box", "value" => "x"}) }
        .to raise_error(Mankai::Jobs::SerializationError) do |error|
          expect(error.cause).to be_a(RangeError)
        end
    end

    it "rejects binary symbols dumped via Serializers::Symbol" do
      serializer = described_class.new([Mankai::Jobs::Serializers::Symbol])

      expect { serializer.dump(sym: "\xFF".b.to_sym) }
        .to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
    end

    it "rejects malformed, cyclic, or overly deep tagged hashes in load" do
      loaded = false
      serializer = described_class.new([custom_serializer(load: ->(raw) {
        loaded = true
        raw
      })])

      expect { serializer.load({"_mankai_jobs" => "box"}) }
        .to raise_error(Mankai::Jobs::SerializationError, /malformed tagged value/)
      expect { serializer.load({"_mankai_jobs" => "box", "value" => "x", "extra" => 1}) }
        .to raise_error(Mankai::Jobs::SerializationError, /malformed tagged value/)
      expect { serializer.load({"_mankai_jobs" => 123, "value" => "x"}) }
        .to raise_error(Mankai::Jobs::SerializationError, /no serializer 123/)
      expect { serializer.load({"_mankai_jobs" => nil, "value" => "x"}) }
        .to raise_error(Mankai::Jobs::SerializationError, /no serializer nil/)
      expect { serializer.load({"_mankai_jobs" => "missing", "value" => "x"}) }
        .to raise_error(Mankai::Jobs::SerializationError, /no serializer "missing"/)

      cyclic = []
      cyclic << cyclic
      expect { serializer.load({"_mankai_jobs" => "box", "value" => cyclic}) }
        .to raise_error(Mankai::Jobs::SerializationError, /circular reference/)

      too_deep = nest_hash(described_class::MAX_DEPTH)
      expect { serializer.load({"_mankai_jobs" => "box", "value" => too_deep}) }
        .to raise_error(Mankai::Jobs::SerializationError, /maximum nesting depth/)

      expect(loaded).to be(false)
    end
  end

  describe Mankai::Jobs::Serializers do
    let(:serializer) { Mankai::Jobs::Serializer.new(described_class::ALL) }
    let(:invalid_utf8) { "\xC3\x28".dup.force_encoding(Encoding::UTF_8) }

    it "raises SerializationError on malformed Time payloads" do
      expect { serializer.load({"_mankai_jobs" => "time", "value" => "not-a-time"}) }
        .to raise_error(Mankai::Jobs::SerializationError) { |error| expect(error.cause).to be_a(ArgumentError) }
      expect { described_class::Time.load(123) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Time.load(nil) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Time.load(invalid_utf8) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { described_class::Time.load("2026-01-01T00:00:00Z".b) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { described_class::Time.load("2026-01-01".encode(Encoding::UTF_16BE)) }
        .to raise_error(Mankai::Jobs::SerializationError)
    end

    it "raises SerializationError on malformed Date payloads" do
      expect { serializer.load({"_mankai_jobs" => "date", "value" => "2026-99-99"}) }
        .to raise_error(Mankai::Jobs::SerializationError) { |error| expect(error.cause).to be_a(Date::Error) }
      expect { described_class::Date.load(123) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Date.load(nil) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Date.load("2026-01-01".b) }.to raise_error(Mankai::Jobs::SerializationError)
    end

    it "raises SerializationError on malformed BigDecimal payloads" do
      expect { serializer.load({"_mankai_jobs" => "big_decimal", "value" => "not-a-number"}) }
        .to raise_error(Mankai::Jobs::SerializationError) { |error| expect(error.cause).to be_a(ArgumentError) }
      expect { described_class::BigDecimal.load(123) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::BigDecimal.load(nil) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::BigDecimal.load({}) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
    end

    it "raises SerializationError on malformed or non-UTF-8 Symbol payloads" do
      expect { described_class::Symbol.load(123) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Symbol.load(nil) }.to raise_error(Mankai::Jobs::SerializationError, /expected a String/)
      expect { described_class::Symbol.load("\xFF".b) }.to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { described_class::Symbol.load("abc".b) }.to raise_error(Mankai::Jobs::SerializationError, /ASCII-8BIT/)
      expect { described_class::Symbol.load(invalid_utf8) }.to raise_error(Mankai::Jobs::SerializationError)
      expect { described_class::Symbol.load("abc".encode(Encoding::UTF_16BE)) }
        .to raise_error(Mankai::Jobs::SerializationError)
    end

    it "requires stdlib time and date when loading Serializers standalone" do
      lib_dir = File.expand_path("../../../../lib", __dir__)
      script = <<~RUBY
        abort("time already loaded") if Time.respond_to?(:iso8601)
        abort("date already loaded") if defined?(Date)
        require "mankai/jobs/serializers"

        time = Time.new(2026, 1, 2, 3, 4, 5, "+09:00")
        dumped_time = Mankai::Jobs::Serializers::Time.dump(time)
        loaded_time = Mankai::Jobs::Serializers::Time.load(dumped_time)
        abort("time mismatch") unless loaded_time == time && loaded_time.utc_offset == 9 * 3600

        date = Date.new(2026, 2, 3)
        abort("date match? failed") unless Mankai::Jobs::Serializers::Date.match?(date)
        dumped_date = Mankai::Jobs::Serializers::Date.dump(date)
        loaded_date = Mankai::Jobs::Serializers::Date.load(dumped_date)
        abort("date mismatch") unless loaded_date == date
        puts "ok"
      RUBY

      stdout, stderr, status = Open3.capture3({"RUBYOPT" => nil}, RbConfig.ruby, "-I#{lib_dir}", "-e", script)
      expect(status).to be_success, "stderr: #{stderr}"
      expect(stdout.strip).to eq("ok")
    end
  end
end
