# frozen_string_literal: true

RSpec.describe Mankai::Cache::Coder do
  let(:entry) { Mankai::Cache::Entry.new(value: {"a" => [1, "é"]}, expires_at: 1_700_000_000.25, version: "v1") }

  it "round-trips entries" do
    coder = described_class.new
    expect(coder.load(coder.dump(entry))).to eq(entry)
  end

  it "round-trips entries without expiry or version" do
    coder = described_class.new
    plain = Mankai::Cache::Entry.new(value: "x", expires_at: nil, version: nil)
    expect(coder.load(coder.dump(plain))).to eq(plain)
  end

  it "compresses large values" do
    coder = described_class.new(compress_threshold: 100)
    big = entry.with(value: "a" * 10_000)
    data = coder.dump(big)
    expect(data.bytesize).to be < 500
    expect(coder.load(data)).to eq(big)
  end

  it "can leave values uncompressed" do
    coder = described_class.new(compress: false)
    expect(coder.dump(entry.with(value: "a" * 10_000)).bytesize).to be > 10_000
  end

  it "defaults to JSON serialization" do
    coder = described_class.new
    expect(coder.serializer).to be(Mankai::Cache::Serializers::JSON)
    data = coder.dump(entry)
    expect(data).to include('{"a":[1,"é"]}'.b)
    expect(coder.load(data)).to eq(entry)
  end

  it "supports explicit :marshal serialization" do
    coder = described_class.new(serializer: :marshal)
    ruby_entry = entry.with(value: {title: "Dune", tags: [:sf], at: Time.utc(2026)})
    expect(coder.load(coder.dump(ruby_entry))).to eq(ruby_entry)
  end

  it "takes a custom serializer" do
    upcase = Module.new do
      def self.dump(value) = value.upcase
      def self.load(data) = data.downcase
    end
    coder = described_class.new(serializer: upcase)
    expect(coder.load(coder.dump(entry.with(value: "abc"))).value).to eq("abc")
  end

  it "raises SerializationError when the serializer cannot dump the value" do
    nan_entry = Mankai::Cache::Entry.new(value: Float::NAN, expires_at: nil, version: nil)
    expect { described_class.new(serializer: :json).dump(nan_entry) }
      .to raise_error(Mankai::Cache::SerializationError, /cannot cache Float with .*JSON/) { |error|
        expect(error.cause).to be_a(JSON::GeneratorError)
      }

    obj_entry = Mankai::Cache::Entry.new(value: Object.new, expires_at: nil, version: nil)
    expect { described_class.new(serializer: :json).dump(obj_entry) }
      .to raise_error(Mankai::Cache::SerializationError, /cannot cache Object/)
  end

  it "rejects unknown serializers and non-positive max_decompressed_size" do
    expect { described_class.new(serializer: :yaml) }.to raise_error(Mankai::Cache::ConfigurationError)
    expect { described_class.new(max_decompressed_size: 0) }.to raise_error(Mankai::Cache::ConfigurationError)
    expect { described_class.new(max_decompressed_size: "1mb") }.to raise_error(Mankai::Cache::ConfigurationError)
  end

  it "loads undecodable data as nil" do
    coder = described_class.new
    expect(coder.load("garbage")).to be_nil
    expect(coder.load("")).to be_nil
    expect(described_class.new(serializer: :marshal).load(coder.dump(entry))).to be_nil
  end

  it "loads truncated data as nil with every serializer" do
    %i[marshal json].each do |serializer|
      coder = described_class.new(serializer: serializer)
      data = coder.dump(entry)
      [13, described_class::HEADER_SIZE + 1, data.bytesize - 1].each do |size|
        expect(coder.load(data.byteslice(0, size))).to be_nil
      end
    end
  end

  it "returns nil when a compressed payload exceeds max_decompressed_size" do
    writer = described_class.new(compress_threshold: 100)
    data = writer.dump(entry.with(value: "a" * 50_000))
    reader = described_class.new(max_decompressed_size: 1024)

    expect(reader.load(data)).to be_nil
  end

  it "loads values of removed classes as nil under :marshal" do
    stub_const("Gone", Struct.new(:a))
    marshal_coder = described_class.new(serializer: :marshal)
    data = marshal_coder.dump(entry.with(value: Gone.new(1)))
    hide_const("Gone")
    expect(marshal_coder.load(data)).to be_nil
  end

  describe "version byte-size limits" do
    it "round-trips versions at the 65,535-byte limit for ASCII and multi-byte UTF-8" do
      ascii = "v" * described_class::MAX_VERSION_BYTESIZE
      utf8 = ("é" * 32_767) + "a"
      expect(utf8.bytesize).to eq(described_class::MAX_VERSION_BYTESIZE)

      %i[json marshal].each do |serializer|
        coder = described_class.new(serializer: serializer)
        [ascii, utf8].each do |version|
          loaded = coder.load(coder.dump(entry.with(version: version)))
          expect(loaded.version).to eq(version)
          expect(loaded.version.encoding).to eq(Encoding::UTF_8)
          expect(loaded.value).to eq(entry.value)
        end
      end
    end

    it "raises SerializationError when version exceeds 65,535 bytes" do
      coder = described_class.new
      oversized = [
        "v" * 65_536,
        "v" * 70_000,
        "é" * 32_768,
        "\u{1F600}" * 16_384
      ]

      oversized.each do |version|
        expect { coder.dump(entry.with(version: version)) }
          .to raise_error(Mankai::Cache::SerializationError, /65535/)
      end
    end

    it "prevents :marshal cache poisoning via 16-bit version length wraparound" do
      marshal_coder = described_class.new(serializer: :marshal)
      forged_hash = Marshal.dump({admin: true})
      poison_65536 = forged_hash + ("a" * (65_536 - forged_hash.bytesize))
      forged_str = Marshal.dump("pwned")
      poison_65538 = "v1" + forged_str + ("x" * (65_536 - forged_str.bytesize))

      [poison_65536, poison_65538].each do |poison_version|
        expect {
          marshal_coder.dump(Mankai::Cache::Entry.new(value: {admin: false}, expires_at: nil, version: poison_version))
        }.to raise_error(Mankai::Cache::SerializationError, /65535/)
      end
    end
  end

  describe "expiry encoding and header validation" do
    it "round-trips epoch 0, negative zero, pre-1970, and nil expiry across compressed and uncompressed entries" do
      coder = described_class.new(compress_threshold: 100)
      values = ["a", "a" * 10_000]

      values.each do |value|
        zero_data = coder.dump(Mankai::Cache::Entry.new(value: value, expires_at: 0.0, version: nil))
        zero_loaded = coder.load(zero_data)
        expect(zero_loaded.value).to eq(value)
        expect(zero_loaded.expires_at).to eq(0.0)
        expect(zero_loaded.expired?(0.0)).to be(true)
        expect(zero_loaded.expired?(1.0)).to be(true)
        expect(zero_loaded.expired?(-1.0)).to be(false)

        neg_zero_loaded = coder.load(coder.dump(Mankai::Cache::Entry.new(value: value, expires_at: -0.0, version: nil)))
        expect(neg_zero_loaded.expires_at).to eq(0.0)
        expect(neg_zero_loaded.expired?(0.0)).to be(true)
        expect(neg_zero_loaded.expired?(-1.0)).to be(false)

        past_loaded = coder.load(coder.dump(Mankai::Cache::Entry.new(value: value, expires_at: -100.0, version: "v1")))
        expect(past_loaded.value).to eq(value)
        expect(past_loaded.expires_at).to eq(-100.0)
        expect(past_loaded.version).to eq("v1")
        expect(past_loaded.expired?(0.0)).to be(true)
        expect(past_loaded.expired?(-100.0)).to be(true)
        expect(past_loaded.expired?(-200.0)).to be(false)

        no_expiry_data = coder.dump(Mankai::Cache::Entry.new(value: value, expires_at: nil, version: nil))
        no_expiry_loaded = coder.load(no_expiry_data)
        expect(no_expiry_loaded.value).to eq(value)
        expect(no_expiry_loaded.expires_at).to be_nil
        expect(no_expiry_loaded.expired?(10**12)).to be(false)

        expect(zero_data.bytesize).to be < 500 if value.bytesize > 1000
        expect(no_expiry_data.bytesize).to be < 500 if value.bytesize > 1000
      end
    end

    it "rejects non-finite, Complex, and non-numeric expires_at in dump" do
      coder = described_class.new
      invalid = [Float::NAN, Float::INFINITY, -Float::INFINITY, Complex(1, 0), Complex(0, 1), 10**400, false, "10"]

      invalid.each do |bad|
        expect { coder.dump(entry.with(expires_at: bad)) }.to raise_error(ArgumentError, /expires_at/)
      end
    end

    it "returns nil when loading legacy format 1 entries" do
      coder = described_class.new
      payload = '{"a":1}'.b
      legacy = [1, 0, 1_700_000_000.25, 0].pack(described_class::HEADER) << payload
      expect(coder.load(legacy)).to be_nil
    end

    it "returns nil when loading entries with unknown flag bits" do
      coder = described_class.new
      data = coder.dump(entry)
      [0b100, 0xFF].each do |flags|
        corrupted = data.dup
        corrupted.setbyte(1, flags)
        expect(coder.load(corrupted)).to be_nil
      end
    end

    it "returns nil when loading entries with non-finite expires_at bytes" do
      coder = described_class.new
      data = coder.dump(entry)
      [Float::NAN, Float::INFINITY, -Float::INFINITY].each do |bad|
        corrupted = data.byteslice(0, 2) + [bad].pack("G") + data.byteslice(10..)
        expect(coder.load(corrupted)).to be_nil
      end
    end

    it "returns nil when HAS_EXPIRY is cleared on an entry with non-zero expires_at bytes" do
      coder = described_class.new
      data = coder.dump(entry)
      corrupted = data.dup
      corrupted.setbyte(1, corrupted.getbyte(1) & ~described_class::HAS_EXPIRY)
      expect(coder.load(corrupted)).to be_nil
    end
  end

  it "validates compress_threshold in initialize" do
    expect(described_class.new(compress_threshold: 0).compress_threshold).to eq(0)
    [-1, nil, 1.5, "1024", false].each do |bad|
      expect { described_class.new(compress_threshold: bad) }
        .to raise_error(Mankai::Cache::ConfigurationError, /compress_threshold/)
    end
  end

  it "rejects circular references and excessive nesting depth in Serializers::JSON without SystemStackError" do
    coder = described_class.new(serializer: :json)
    cyclic_array = []
    cyclic_array << cyclic_array
    cyclic_hash = {}
    cyclic_hash["self"] = cyclic_hash

    expect { coder.dump(entry.with(value: cyclic_array)) }
      .to raise_error(Mankai::Cache::SerializationError, /circular/)
    expect { coder.dump(entry.with(value: cyclic_hash)) }
      .to raise_error(Mankai::Cache::SerializationError, /circular/)

    deep = 1
    110.times { deep = [deep] }
    expect { coder.dump(entry.with(value: deep)) }
      .to raise_error(Mankai::Cache::SerializationError, /depth/)

    shared = {"x" => 1}
    loaded = coder.load(coder.dump(entry.with(value: [shared, shared])))
    expect(loaded.value).to eq([{"x" => 1}, {"x" => 1}])
  end
end
