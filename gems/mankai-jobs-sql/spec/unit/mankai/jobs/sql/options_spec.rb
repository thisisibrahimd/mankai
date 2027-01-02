# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Options do
  let(:invalid_utf8) { "\xC3\x28".dup.force_encoding(Encoding::UTF_8) }
  let(:utf16_prefix) { "jobs_".encode(Encoding::UTF_16BE) }

  describe ".call" do
    it "accepts the documented empty hooks hash" do
      options = described_class.call(hooks: {})

      expect(options[:hooks]).to eq({})
    end

    it "rejects non-Hash options with ConfigurationError" do
      expect { described_class.call("bad") }.to raise_error(Mankai::Jobs::ConfigurationError, /Hash/)
      expect { described_class.call(nil) }.to raise_error(Mankai::Jobs::ConfigurationError, /Hash/)
    end

    it "rejects non-Hash worker and dispatcher entries such as [nil] and handles invalid-UTF-8 keys safely" do
      expect { described_class.call(workers: [nil]) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(dispatchers: [nil]) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(workers: ["bad"]) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(workers: [{123 => 1}]) }.not_to raise_error
      expect { described_class.call(workers: [{invalid_utf8 => 1}]) }.not_to raise_error
      expect { described_class.call(dispatchers: [{invalid_utf8 => 1}]) }.not_to raise_error
    end

    it "rejects invalid hook keys and non-callable hook values (including nil and empty hashes)" do
      expect { described_class.call(hooks: {123 => ->(_) {}}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(hooks: {nil => ->(_) {}}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(hooks: {invalid_utf8 => ->(_) {}}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(hooks: {utf16_prefix => ->(_) {}}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(hooks: {worker_start: nil}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.call(hooks: {worker_start: {}}) }.to raise_error(Mankai::Jobs::ConfigurationError)
    end

    it "rejects invalid UTF-8 and non-UTF-8 table_prefix values with ConfigurationError" do
      [invalid_utf8, utf16_prefix, "jobs_\x00", 123, nil].each do |bad|
        expect { described_class.call(table_prefix: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end

    it "rejects non-finite and Complex polling, hung, and retention durations with ConfigurationError" do
      [Float::INFINITY, -Float::INFINITY, Float::NAN, Complex(1, 0)].each do |bad|
        expect { described_class.call(workers: [{polling_interval: bad}]) }
          .to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(workers: [{fallback_polling_interval: bad}]) }
          .to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(dispatchers: [{polling_interval: bad}]) }
          .to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(hung_after: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(hung_grace: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(retention: {"*" => bad}) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.call(retention: {"*" => {succeeded: bad}}) }
          .to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end
  end

  describe Mankai::Jobs::SQL::Tables do
    it "rejects non-String/Symbol, invalid UTF-8, and non-UTF-8 prefixes with ConfigurationError" do
      expect(described_class.valid_prefix?(:jobs_)).to be(true)
      [invalid_utf8, utf16_prefix, "jobs_\x00", 123, nil].each do |bad|
        expect { described_class.new(bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end
  end

  describe Mankai::Jobs::SQL::Retention do
    it "rejects non-Hash retention, invalid queue/state keys, and non-finite or Complex durations" do
      expect { described_class.normalize("bad") }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize(123 => 60) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize("" => 60) }.to raise_error(Mankai::Jobs::ConfigurationError, /non-empty/)
      expect { described_class.normalize(invalid_utf8 => 60) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize(utf16_prefix => 60) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize("q\x00x" => 60) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize("*" => {123 => 60}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize("*" => {invalid_utf8 => 60}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.normalize("*" => {utf16_prefix => 60}) }.to raise_error(Mankai::Jobs::ConfigurationError)

      [Float::INFINITY, -Float::INFINITY, Float::NAN, Complex(1, 0), 0, -5, false].each do |bad|
        expect { described_class.normalize("*" => bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.normalize("*" => {failed: bad}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end
  end
end
