# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Records do
  describe ".error_json" do
    it "sanitizes binary ASCII-8BIT, invalid UTF-8, and UTF-16BE exception messages and backtraces" do
      binary_msg = "boom \xFF\xFE\x80".b
      invalid_utf8 = "bad \xFF byte".dup.force_encoding(Encoding::UTF_8)
      utf16_line = "app/job.rb:1:in 'call'".encode(Encoding::UTF_16BE)

      error = Mankai::Jobs::ErrorInfo.new(
        class_name: invalid_utf8,
        message: binary_msg,
        backtrace: [utf16_line, "trace \xC3\x28".dup.force_encoding(Encoding::UTF_8)]
      )

      json = described_class.error_json(error)
      expect(json.encoding).to eq(Encoding::UTF_8)
      expect(json.valid_encoding?).to be(true)

      parsed = JSON.parse(json)
      expect(parsed["class"]).to include("bad ")
      expect(parsed["message"]).to include("boom ")
      expect(parsed["backtrace"].first).to eq("app/job.rb:1:in 'call'")
    end

    it "keeps heavily escaped NUL-byte messages under MAX_BYTES" do
      error = Mankai::Jobs::ErrorInfo.new(
        class_name: "RuntimeError",
        message: "\x00" * 30_000,
        backtrace: ["a.rb:1"]
      )

      json = described_class.error_json(error)
      expect(json.bytesize).to be <= described_class::MAX_BYTES
      expect(JSON.parse(json)["message"]).to end_with(described_class::TRUNCATED)
    end

    it "truncates oversized class_name to stay under MAX_BYTES" do
      error = Mankai::Jobs::ErrorInfo.new(
        class_name: "C" * 70_000,
        message: "boom",
        backtrace: ["a.rb:1"]
      )

      json = described_class.error_json(error)
      expect(json.bytesize).to be <= described_class::MAX_BYTES
      expect(JSON.parse(json)["class"]).to end_with(described_class::TRUNCATED)
    end
  end

  describe ".safe_json" do
    it "sanitizes invalid UTF-8, binary strings, and non-finite floats" do
      metadata = {
        "bin" => "\xFF\xFE".b,
        "bad" => "x\xFFy".dup.force_encoding(Encoding::UTF_8),
        "nan" => Float::NAN,
        "inf" => Float::INFINITY
      }

      json = described_class.safe_json(metadata)
      expect(json.encoding).to eq(Encoding::UTF_8)
      expect(json.valid_encoding?).to be(true)
      parsed = JSON.parse(json)
      expect(parsed["nan"]).to eq("NaN")
      expect(parsed["inf"]).to eq("Infinity")
    end

    it "handles purely cyclic metadata without raising JSON::NestingError" do
      cyclic = {}
      cyclic["self"] = cyclic

      json = described_class.safe_json(cyclic)
      expect(JSON.parse(json)).to eq("self" => "[circular]")
    end

    it "sanitizes custom #to_json returning invalid UTF-8 or raising, and String subclasses" do
      bad_utf8_obj = Object.new
      bad_utf8_obj.define_singleton_method(:to_json) { |*| "\"\xFF\xFE\"".b }
      bad_utf8_obj.define_singleton_method(:to_s) { "custom-bad-utf8" }

      raising_obj = Object.new
      raising_obj.define_singleton_method(:to_json) { |*| raise "to_json boom" }
      raising_obj.define_singleton_method(:to_s) { "custom-raising" }

      bad_string_class = Class.new(String) do
        def to_json(*)
          raise JSON::GeneratorError, "bad subclass"
        end
      end

      json = described_class.safe_json(
        "bad_utf8" => bad_utf8_obj,
        "raising" => raising_obj,
        "subclass" => bad_string_class.new("plain-text")
      )
      expect(json.encoding).to eq(Encoding::UTF_8)
      expect(json.valid_encoding?).to be(true)
      expect(JSON.parse(json)).to eq(
        "bad_utf8" => "custom-bad-utf8",
        "raising" => "custom-raising",
        "subclass" => "plain-text"
      )
    end
  end
end
