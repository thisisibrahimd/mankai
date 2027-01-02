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

    it "rejects invalid-encoding prefixes with ConfigurationError" do
      [
        "run".encode("UTF-16BE"),
        "run".encode("UTF-16LE"),
        "run".encode("UTF-32BE"),
        "r\xffn".dup.force_encoding("UTF-8"),
        "r\xffn".b,
        "r\xe9n".dup.force_encoding("ISO-8859-1"),
        "run".encode("ISO-2022-JP")
      ].each do |prefix|
        expect { described_class.new(prefix: prefix) }
          .to raise_error(Mankai::ID::ConfigurationError, /prefix/)
      end
    end

    it "rejects invalid-encoding delimiters with ConfigurationError" do
      [
        "_".encode("UTF-16BE"),
        "_".encode("UTF-16LE"),
        "_".encode("UTF-32BE"),
        "\xff".dup.force_encoding("UTF-8"),
        "\xff".b,
        "\xe9".dup.force_encoding("ISO-8859-1"),
        "_".encode("ISO-2022-JP")
      ].each do |delimiter|
        expect { described_class.new(prefix: "run", delimiter: delimiter) }
          .to raise_error(Mankai::ID::ConfigurationError, /delimiter/)
      end
    end

    it "accepts valid UTF-8 non-ASCII delimiters and normalizes ASCII encodings to frozen UTF-8" do
      arrow = described_class.new(prefix: "run", delimiter: "→")
      generated = arrow.generate

      expect(arrow.parse(generated)).to be_success
      expect(arrow.delimiter.encoding).to eq(Encoding::UTF_8)

      ascii_type = described_class.new(
        prefix: "run".encode("US-ASCII"),
        delimiter: "_".b
      )
      expect(ascii_type.prefix).to be_frozen
      expect(ascii_type.prefix.encoding).to eq(Encoding::UTF_8)
      expect(ascii_type.delimiter).to be_frozen
      expect(ascii_type.delimiter.encoding).to eq(Encoding::UTF_8)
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

    it "returns a frozen valid UTF-8 string across prefix and delimiter configurations" do
      [
        described_class.new(prefix: "run"),
        described_class.new(prefix: "run".encode("US-ASCII"), delimiter: "_".encode("US-ASCII")),
        described_class.new(prefix: "run".b, delimiter: "_".b),
        described_class.new(prefix: "run", delimiter: "→"),
        described_class.new(prefix: "run", delimiter: "")
      ].each do |configured|
        id = configured.generate(time: time, random: Random.new(7))

        expect(id).to be_frozen
        expect(id.encoding).to eq(Encoding::UTF_8)
        expect(id.valid_encoding?).to be(true)
        expect(id.length).to eq(configured.length)
      end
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
      expect(type.parse("runner_#{valid}").failure).to eq(:wrong_prefix)
      expect(type.parse("runner-#{valid}").failure).to eq(:wrong_prefix)
      expect(type.parse("_#{valid}").failure).to eq(:wrong_prefix)
      expect(type.parse(valid).failure).to eq(:wrong_prefix)
    end

    it "fails with :wrong_prefix for longer prefixes when delimiter is empty" do
      no_delim = described_class.new(prefix: "run", delimiter: "")

      expect(no_delim.parse("run#{valid}")).to be_success
      expect(no_delim.parse("runner#{valid}").failure).to eq(:wrong_prefix)
      expect(no_delim.parse("job#{valid}").failure).to eq(:wrong_prefix)
      expect(no_delim.parse("run_#{valid}").failure).to eq(:wrong_delimiter)
    end

    it "fails for the wrong delimiter" do
      expect(type.parse("run-#{valid}").failure).to eq(:wrong_delimiter)
      expect(type.parse("run#{valid}").failure).to eq(:wrong_delimiter)
      expect(type.parse("run__#{valid}").failure).to eq(:wrong_delimiter)
      expect(type.parse("run-_#{valid}").failure).to eq(:wrong_delimiter)
    end

    it "classifies prefix vs delimiter failures across multi-char, UTF-8, and letter delimiters" do
      dashed = described_class.new(prefix: "run", delimiter: "--")
      expect(dashed.parse("runner--#{valid}").failure).to eq(:wrong_prefix)
      expect(dashed.parse("run---#{valid}").failure).to eq(:wrong_delimiter)
      expect(dashed.parse("run-#{valid}").failure).to eq(:wrong_delimiter)

      arrow = described_class.new(prefix: "run", delimiter: "→")
      expect(arrow.parse("runner→#{valid}").failure).to eq(:wrong_prefix)
      expect(arrow.parse("run→→#{valid}").failure).to eq(:wrong_delimiter)
      expect(arrow.parse("run-#{valid}").failure).to eq(:wrong_delimiter)

      letter = described_class.new(prefix: "run", delimiter: "x")
      expect(letter.parse("runnerx#{valid}").failure).to eq(:wrong_prefix)
      expect(letter.parse("run-x#{valid}").failure).to eq(:wrong_delimiter)
      expect(letter.parse("run_#{valid}").failure).to eq(:wrong_delimiter)
      expect(letter.parse("run#{valid}").failure).to eq(:wrong_delimiter)

      same_end = described_class.new(prefix: "box", delimiter: "x")
      expect(same_end.parse("box#{valid}").failure).to eq(:wrong_delimiter)
      expect(same_end.parse("boxerx#{valid}").failure).to eq(:wrong_prefix)
    end

    it "returns the ULID parsing failure for an invalid ULID part" do
      expect(type.parse("run_#{valid.upcase}").failure).to eq(:not_lowercase)
    end

    it "rejects non-UTF-8-compatible, invalid UTF-8, binary, and ISO-8859-1 inputs without raising" do
      arrow = described_class.new(prefix: "run", delimiter: "→")

      [
        "run_#{valid}".encode("UTF-16BE"),
        "run_#{"\u3131" * 26}".encode("UTF-16BE"),
        "run_#{valid}".encode("UTF-16LE"),
        "run_#{valid}".encode("UTF-32BE"),
        "run_#{valid}".encode("ISO-2022-JP"),
        "r\xffn_#{valid}".dup.force_encoding("UTF-8"),
        "run_#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        ("\xff" * 30).dup.force_encoding("UTF-8"),
        "r\xffn_#{valid}".b,
        "run_#{valid[0, 25]}\xff".b,
        "run\xff#{valid}".b,
        "run\xe9#{valid}".dup.force_encoding("ISO-8859-1")
      ].each do |input|
        expect(type.parse(input).failure).to eq(:invalid_character)
        expect(arrow.parse(input).failure).to eq(:invalid_character)
      end
    end

    it "returns Failure for oversized input" do
      expect(type.parse("run_#{"0" * 100_000}")).to be_failure
    end

    it "accepts valid pure-ASCII binary and US-ASCII inputs and returns frozen UTF-8 fields" do
      ["run_#{valid}".b, "run_#{valid}".encode("US-ASCII")].each do |input|
        id = type.parse(input).value!
        [id.prefix, id.delimiter, id.ulid].each do |field|
          expect(field).to be_frozen
          expect(field.encoding).to eq(Encoding::UTF_8)
        end
      end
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

    it "returns false and nil for invalid-encoding, binary, and oversized inputs" do
      arrow = described_class.new(prefix: "run", delimiter: "→")

      [
        "run_#{valid}".encode("UTF-16BE"),
        "run_#{"\u3131" * 26}".encode("UTF-16BE"),
        "run_#{valid}".encode("UTF-16LE"),
        "run_#{valid}".encode("UTF-32BE"),
        "run_#{valid}".encode("ISO-2022-JP"),
        "run_#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        "run_#{valid[0, 25]}\xff".b,
        "run\xe9#{valid}".dup.force_encoding("ISO-8859-1"),
        "run_#{"0" * 100_000}"
      ].each do |input|
        expect(type.valid?(input)).to be(false)
        expect(type.time(input)).to be_nil
        expect(arrow.valid?(input)).to be(false)
        expect(arrow.time(input)).to be_nil
      end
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
