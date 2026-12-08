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
  end
end
