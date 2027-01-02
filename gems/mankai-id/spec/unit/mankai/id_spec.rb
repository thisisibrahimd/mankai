# frozen_string_literal: true

RSpec.describe Mankai::ID do
  let(:valid) { "01jf8x6r3k9q2m5v7w4y0z1a2b" }

  describe ".parse" do
    it "parses an id of an unknown type from its delimiter" do
      id = described_class.parse("evt-#{valid}", delimiter: "-").value!

      expect(id.prefix).to eq("evt")
      expect(id.delimiter).to eq("-")
      expect(id.ulid).to eq(valid)
    end

    it "defaults the delimiter to _" do
      expect(described_class.parse("evt_#{valid}").value!.prefix).to eq("evt")
    end

    it "fails when the delimiter is missing" do
      expect(described_class.parse("evt-#{valid}").failure).to eq(:wrong_delimiter)
    end

    it "fails when there is no prefix" do
      expect(described_class.parse("_#{valid}").failure).to eq(:missing_prefix)
    end

    it "rejects a prefix that isn't 1 to 63 lowercase ASCII letters" do
      expect(described_class.parse("EVT-#{valid}", delimiter: "-").failure).to eq(:invalid_prefix)
      expect(described_class.parse("ev t-#{valid}", delimiter: "-").failure).to eq(:invalid_prefix)
      expect(described_class.parse("evt9-#{valid}", delimiter: "-").failure).to eq(:invalid_prefix)
      expect(described_class.parse("#{"a" * 64}-#{valid}", delimiter: "-").failure)
        .to eq(:invalid_prefix)
    end

    it "accepts a prefix of 63 letters" do
      expect(described_class.parse("#{"a" * 63}-#{valid}", delimiter: "-")).to be_success
    end

    it "rejects a prefix that isn't letters when the delimiter is empty" do
      expect(described_class.parse("evt9#{valid}", delimiter: "").failure).to eq(:invalid_prefix)
      expect(described_class.parse("evt#{valid}", delimiter: "").value!.prefix).to eq("evt")
    end

    it "raises ConfigurationError for an invalid delimiter" do
      expect { described_class.parse("evt #{valid}", delimiter: " ") }
        .to raise_error(Mankai::ID::ConfigurationError, /whitespace/)
      expect { described_class.parse("evt_#{valid}", delimiter: "-" * 9) }
        .to raise_error(Mankai::ID::ConfigurationError, /at most 8/)
      expect { described_class.parse("evt_#{valid}", delimiter: nil) }
        .to raise_error(Mankai::ID::ConfigurationError, /String/)
    end

    it "returns the ULID parsing failure" do
      expect(described_class.parse("evt_#{valid.upcase}").failure).to eq(:not_lowercase)
    end

    it "rejects non-ASCII-compatible encodings without raising" do
      [
        "evt_#{valid}".encode("UTF-16BE"),
        "evt_#{"\u3131" * 26}".encode("UTF-16BE"),
        "evt_#{valid}".encode("UTF-16LE"),
        "evt_#{valid}".encode("UTF-32BE"),
        "evt_#{valid}".encode("ISO-2022-JP")
      ].each do |input|
        expect(described_class.parse(input).failure).to eq(:invalid_character)
      end
    end

    it "rejects invalid UTF-8 byte sequences in prefix or ULID without raising" do
      [
        "e\xfft_#{valid}".dup.force_encoding("UTF-8"),
        "evt_#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        ("\xff" * 30).dup.force_encoding("UTF-8")
      ].each do |input|
        expect(described_class.parse(input).failure).to eq(:invalid_character)
      end
    end

    it "rejects non-ASCII binary and ISO-8859-1 inputs including with UTF-8 delimiters" do
      expect(described_class.parse("e\xfft_#{valid}".b).failure).to eq(:invalid_character)
      expect(described_class.parse("evt_#{valid[0, 25]}\xff".b).failure).to eq(:invalid_character)
      expect(described_class.parse("evt\xff#{valid}".b, delimiter: "→").failure)
        .to eq(:invalid_character)
      expect(
        described_class.parse("evt\xe9#{valid}".dup.force_encoding("ISO-8859-1"), delimiter: "→")
          .failure
      ).to eq(:invalid_character)
    end

    it "parses valid UTF-8 non-ASCII delimiters and normalizes pure-ASCII binary/US-ASCII to frozen UTF-8" do
      arrow_id = described_class.parse("evt→#{valid}", delimiter: "→").value!
      expect(arrow_id.prefix).to eq("evt")
      expect(arrow_id.delimiter).to eq("→")
      expect(arrow_id.ulid).to eq(valid)
      expect(arrow_id.prefix).to be_frozen
      expect(arrow_id.delimiter).to be_frozen
      expect(arrow_id.ulid).to be_frozen

      ["evt_#{valid}".b, "evt_#{valid}".encode("US-ASCII")].each do |input|
        id = described_class.parse(input).value!
        [id.prefix, id.delimiter, id.ulid].each do |field|
          expect(field).to be_frozen
          expect(field.encoding).to eq(Encoding::UTF_8)
        end
      end
    end

    it "returns frozen copies isolated from caller mutations to input and delimiter" do
      mutable_input = +"evt-#{valid}"
      mutable_delimiter = +"-"
      id = described_class.parse(mutable_input, delimiter: mutable_delimiter).value!

      mutable_input.replace("zzz-000")
      mutable_delimiter.replace("?")

      expect(id.prefix).to eq("evt")
      expect(id.delimiter).to eq("-")
      expect(id.ulid).to eq(valid)
      expect(id.prefix).to be_frozen
      expect(id.delimiter).to be_frozen
      expect(id.ulid).to be_frozen
    end

    it "returns Failure for oversized input" do
      expect(described_class.parse("evt_#{"0" * 100_000}")).to be_failure
    end

    it "raises ConfigurationError for an invalid-encoding delimiter" do
      [
        "_".encode("UTF-16BE"),
        "_".encode("UTF-16LE"),
        "_".encode("UTF-32BE"),
        "\xff".dup.force_encoding("UTF-8"),
        "\xff".b,
        "\xe9".dup.force_encoding("ISO-8859-1"),
        "_".encode("ISO-2022-JP")
      ].each do |delimiter|
        expect { described_class.parse("evt_#{valid}", delimiter: delimiter) }
          .to raise_error(Mankai::ID::ConfigurationError, /delimiter/)
      end
    end
  end
end
