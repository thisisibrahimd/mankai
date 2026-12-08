# frozen_string_literal: true

RSpec.describe Mankai::ID::IdType do
  let(:valid) { "01jf8x6r3k9q2m5v7w4y0z1a2b" }
  let(:time) { Time.utc(2026, 12, 7, 10, 0, 0) }
  let(:type) { described_class.new(prefix: "run") }

  describe "#initialize" do
    it "defaults the delimiter to _" do
      expect(type.delimiter).to eq("_")
      expect(type.generate).to start_with("run_")
    end

    it "accepts a 1 to 63 letter lowercase prefix" do
      expect(described_class.new(prefix: "run").prefix).to eq("run")
      expect(described_class.new(prefix: "a" * 63).prefix.length).to eq(63)
    end

    it "rejects invalid prefixes, naming the rule" do
      ["Run", "run2", "run_job", "", "a" * 64].each do |prefix|
        expect { described_class.new(prefix: prefix) }
          .to raise_error(Mankai::ID::ConfigurationError, /prefix/)
      end
    end

    it "accepts any delimiter without whitespace or control characters" do
      ["_", "-", ":", ".", "/", "--", "::", "x", ""].each do |delimiter|
        type = described_class.new(prefix: "run", delimiter: delimiter)
        id = type.generate

        expect(type.delimiter).to eq(delimiter)
        expect(id).to start_with("run#{delimiter}")
        expect(Mankai::ID::ULID.parse(id[-26..])).to be_success
      end
    end

    it "rejects invalid delimiters, naming the rule" do
      [" ", "\t", "\n", "123456789"].each do |delimiter|
        expect { described_class.new(prefix: "run", delimiter: delimiter) }
          .to raise_error(Mankai::ID::ConfigurationError, /delimiter/)
      end
    end

    it "is a frozen value object" do
      expect(type).to be_frozen
      expect(type).to eq(described_class.new(prefix: "run", delimiter: "_"))
      expect(type).not_to eq(described_class.new(prefix: "job"))
    end
  end

  describe "#generate" do
    it "puts the prefix, the delimiter and a new ULID together" do
      id = described_class.new(prefix: "job").generate

      expect(id).to match(/\Ajob_[0-7][0-9a-hjkmnp-tv-z]{25}\z/)
    end

    it "supports deterministic generation" do
      first = type.generate(time: time, random: Random.new(7))
      second = type.generate(time: time, random: Random.new(7))

      expect(first).to eq(second)
    end
  end

  describe "#parse" do
    it "returns the id's prefix, delimiter and ULID" do
      id = type.parse("run_#{valid}").value!

      expect(id.prefix).to eq("run")
      expect(id.delimiter).to eq("_")
      expect(id.ulid).to eq(valid)
      expect(id.to_s).to eq("run_#{valid}")
    end

    it "parses even when the delimiter is a letter" do
      letter = described_class.new(prefix: "run", delimiter: "x")

      expect(letter.parse("runx#{valid}").value!.ulid).to eq(valid)
    end

    it "fails for another type's prefix" do
      expect(type.parse("job_#{valid}").failure).to eq(:wrong_prefix)
    end

    it "fails for the wrong delimiter" do
      expect(type.parse("run-#{valid}").failure).to eq(:wrong_delimiter)
    end

    it "returns the ULID parsing failure for an invalid ULID part" do
      expect(type.parse("run_#{valid.upcase}").failure).to eq(:not_lowercase)
    end
  end

  describe "#valid? and #time" do
    it "checks ids and reads their creation time" do
      id = type.generate(time: time, random: Random.new(1))

      expect(type.valid?(id)).to be(true)
      expect(type.valid?("run_nope")).to be(false)
      expect(type.time(id)).to eq(Mankai::ID::ULID.time(id[-26..]))
      expect(type.time("run_nope")).to be_nil
    end

    it "sorts ids of one type by their ULIDs" do
      earlier = type.generate(time: time, random: Random.new(1))
      later = type.generate(time: time + Rational(1, 1000), random: Random.new(1))

      expect(earlier < later).to be(true)
    end
  end

  describe "#length" do
    it "is the prefix, delimiter and ULID lengths together" do
      expect(type.length).to eq(30)
      expect(described_class.new(prefix: "run", delimiter: "").length).to eq(29)
    end
  end
end
