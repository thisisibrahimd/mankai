# frozen_string_literal: true

RSpec.describe Mankai::ID::ULID do
  subject(:ulid_module) { described_class }

  let(:time) { Time.utc(2026, 12, 7, 10, 0, 0) + Rational(123, 1000) }
  let(:valid) { "01jf8x6r3k9q2m5v7w4y0z1a2b" }

  before { ulid_module.reset! }
  after { ulid_module.reset! }

  describe ".generate" do
    it "returns 26 lowercase Crockford characters, starting at most with 7" do
      ulid = ulid_module.generate

      expect(ulid.length).to eq(26)
      expect(ulid).to match(/\A[0-7][0-9a-hjkmnp-tv-z]{25}\z/)
    end

    it "encodes the generation time in the first 48 bits" do
      ulid = ulid_module.generate(time: time, random: Random.new(1))

      milliseconds = (time.to_r * 1000).floor
      expect(ulid_module.time(ulid)).to eq(Time.at(Rational(milliseconds, 1000)).utc)
    end

    it "sorts ULIDs from different milliseconds by generation time" do
      earlier = ulid_module.generate(time: time, random: Random.new(1))
      later = ulid_module.generate(time: time + Rational(1, 1000), random: Random.new(1))

      expect(earlier < later).to be(true)
    end

    it "generates 1,000 unique, increasing ULIDs in one millisecond across 4 threads" do
      allow(Time).to receive(:now).and_return(time)
      allow(SecureRandom).to receive(:bytes).and_return("\x00" * 10)

      generated = []
      lock = Mutex.new
      threads = 4.times.map do
        Thread.new do
          250.times do
            lock.synchronize { generated << ulid_module.generate }
          end
        end
      end
      threads.each(&:join)

      expect(generated.uniq.length).to eq(1000)
      expect(generated).to eq(generated.sort)
    end

    it "raises when the random part overflows within one millisecond" do
      allow(Time).to receive(:now).and_return(time)
      ulid_module.instance_variable_set(:@pid, Process.pid)
      ulid_module.instance_variable_set(:@last_ms, (time.to_r * 1000).floor)
      ulid_module.instance_variable_set(:@last_random, (1 << 80) - 1)

      expect { ulid_module.generate }.to raise_error(Mankai::ID::OverflowError)
    end

    it "generates a different ULID in a forked child within the parent's last millisecond",
      skip: (Process.respond_to?(:fork) ? false : "needs fork") do
      allow(Time).to receive(:now).and_return(time)
      parent_first = ulid_module.generate

      reader, writer = IO.pipe
      child = fork do
        reader.close
        writer.write(ulid_module.generate)
        writer.close
        exit!(0)
      end
      writer.close
      child_ulid = reader.read
      reader.close
      Process.wait(child)

      expect(child_ulid).to match(/\A[0-7][0-9a-hjkmnp-tv-z]{25}\z/)
      expect(child_ulid).not_to eq(ulid_module.generate)
      expect(child_ulid).not_to eq(parent_first)
    end

    it "generates the same ULID from the same time and identically seeded random sources" do
      first = ulid_module.generate(time: time, random: Random.new(42))
      second = ulid_module.generate(time: time, random: Random.new(42))

      expect(first).to eq(second)
    end

    it "takes its random bits from SecureRandom when no source is given" do
      expect(SecureRandom).to receive(:bytes).with(10).and_return("\x01" * 10)

      ulid = ulid_module.generate

      expect(ulid_module.decode(ulid) & ((1 << 80) - 1)).to eq(0x01010101010101010101)
    end
  end

  describe ".parse" do
    it "returns Success for a valid lowercase ULID" do
      result = ulid_module.parse(valid)

      expect(result).to be_success
      expect(result.value!).to eq(valid)
    end

    it "rejects an uppercase ULID" do
      expect(ulid_module.parse(valid.upcase).failure).to eq(:not_lowercase)
    end

    it "rejects the wrong length" do
      expect(ulid_module.parse(valid[0..-2]).failure).to eq(:invalid_length)
    end

    it "rejects characters outside the alphabet" do
      expect(ulid_module.parse("#{valid[0..-2]}u").failure).to eq(:invalid_character)
    end

    it "rejects a ULID that overflows 128 bits" do
      expect(ulid_module.parse("z#{valid[1..]}").failure).to eq(:overflow)
    end
  end

  describe ".normalize" do
    it "converts an uppercase ULID to lowercase" do
      expect(ulid_module.normalize(valid.upcase).value!).to eq(valid)
    end

    it "never normalizes implicitly while parsing" do
      expect(ulid_module.parse(valid.upcase)).to be_failure
    end

    it "returns the parsing failure for invalid input" do
      expect(ulid_module.normalize("not-a-ulid").failure).to eq(:invalid_length)
    end
  end

  describe ".time" do
    it "returns nil for an invalid ULID" do
      expect(ulid_module.time("nope")).to be_nil
    end
  end

  describe "binary conversion" do
    it "round-trips a ULID through 16 bytes" do
      bytes = ulid_module.to_bytes(valid)

      expect(bytes.bytesize).to eq(16)
      expect(ulid_module.from_bytes(bytes)).to eq(valid)
    end

    it "round-trips the largest ULID" do
      largest = "7#{"z" * 25}"

      expect(ulid_module.to_bytes(largest)).to eq("\xff".b * 16)
      expect(ulid_module.from_bytes(ulid_module.to_bytes(largest))).to eq(largest)
    end

    it "raises for an invalid ULID or the wrong number of bytes" do
      expect { ulid_module.to_bytes("nope") }.to raise_error(Mankai::ID::InvalidIdError)
      expect { ulid_module.from_bytes("short") }.to raise_error(Mankai::ID::InvalidIdError)
    end
  end
end
