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

  it "serializes with JSON" do
    coder = described_class.new(serializer: :json)
    data = coder.dump(entry)
    expect(data).to include('{"a":[1,"é"]}'.b)
    expect(coder.load(data)).to eq(entry)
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
    entry = Mankai::Cache::Entry.new(value: Float::NAN, expires_at: nil, version: nil)
    expect { described_class.new(serializer: :json).dump(entry) }
      .to raise_error(Mankai::Cache::SerializationError, /cannot cache Float with .*JSON/) { |error|
        expect(error.cause).to be_a(JSON::GeneratorError)
      }
  end

  it "rejects unknown serializers" do
    expect { described_class.new(serializer: :yaml) }.to raise_error(Mankai::Cache::ConfigurationError)
  end

  it "loads undecodable data as nil" do
    coder = described_class.new
    expect(coder.load("garbage")).to be_nil
    expect(coder.load("")).to be_nil
    expect(described_class.new(serializer: :json).load(coder.dump(entry))).to be_nil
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

  it "loads values of removed classes as nil" do
    stub_const("Gone", Struct.new(:a))
    data = described_class.new.dump(entry.with(value: Gone.new(1)))
    hide_const("Gone")
    expect(described_class.new.load(data)).to be_nil
  end
end
