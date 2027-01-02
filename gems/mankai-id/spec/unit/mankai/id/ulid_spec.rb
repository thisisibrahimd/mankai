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

    it "rejects crafted 52-byte and 26-byte UTF-16BE and other non-ASCII-compatible encodings" do
      crafted_52b = ("\u3131" * 26).encode("UTF-16BE")
      crafted_26b = ("\u3131" * 13).encode("UTF-16BE")

      [
        crafted_52b,
        crafted_26b,
        valid.encode("UTF-16BE"),
        ("0" * 26).encode("UTF-16BE"),
        valid.encode("UTF-16LE"),
        valid.encode("UTF-32BE"),
        valid.encode("ISO-2022-JP")
      ].each do |input|
        expect(ulid_module.parse(input).failure).to eq(:invalid_character)
      end
    end

    it "rejects invalid UTF-8 and invalid US-ASCII byte sequences without raising" do
      [
        ("\xff" * 26).dup.force_encoding("UTF-8"),
        "#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        "\xff".dup.force_encoding("UTF-8"),
        "\xff".dup.force_encoding("US-ASCII"),
        "#{valid[0, 25]}\xff".dup.force_encoding("US-ASCII")
      ].each do |input|
        expect(ulid_module.parse(input).failure).to eq(:invalid_character)
      end
    end

    it "rejects non-ASCII binary, ISO-8859-1, and multi-byte UTF-8 inputs" do
      [
        "\xff".b,
        ("\xff" * 26).b,
        "#{valid[0, 25]}\xff".b,
        "\xc9".dup.force_encoding("ISO-8859-1"),
        ("\xc9" * 26).dup.force_encoding("ISO-8859-1"),
        "\u00C9" * 13,
        "#{"0" * 24}\u00C9"
      ].each do |input|
        expect(ulid_module.parse(input).failure).to eq(:invalid_character)
      end

      expect(ulid_module.parse("\u00e9" * 26).failure).to eq(:invalid_length)
    end

    it "rejects oversized strings and non-String inputs" do
      expect(ulid_module.parse("0" * 100_000).failure).to eq(:invalid_length)
      expect(ulid_module.parse(nil).failure).to eq(:invalid_character)
      expect(ulid_module.parse(123).failure).to eq(:invalid_character)
    end

    it "returns a frozen UTF-8 copy isolated from caller mutation" do
      mutable = valid.dup
      result = ulid_module.parse(mutable)

      expect(result).to be_success
      expect(result.value!).to eq(valid)
      expect(result.value!).to be_frozen
      expect(result.value!.encoding).to eq(Encoding::UTF_8)
      expect(mutable).not_to be_frozen

      mutable[0] = "7"
      expect(result.value!).to eq(valid)

      [valid.encode("US-ASCII"), valid.b, valid.encode("ISO-8859-1")].each do |input|
        parsed = ulid_module.parse(input).value!
        expect(parsed).to eq(valid)
        expect(parsed).to be_frozen
        expect(parsed.encoding).to eq(Encoding::UTF_8)
      end
    end
  end

  describe ".normalize" do
    it "converts an uppercase ULID to lowercase" do
      result = ulid_module.normalize(valid.upcase)

      expect(result.value!).to eq(valid)
      expect(result.value!).to be_frozen
      expect(result.value!.encoding).to eq(Encoding::UTF_8)
    end

    it "never normalizes implicitly while parsing" do
      expect(ulid_module.parse(valid.upcase)).to be_failure
    end

    it "returns the parsing failure for invalid input" do
      expect(ulid_module.normalize("not-a-ulid").failure).to eq(:invalid_length)
      expect(ulid_module.normalize(nil).failure).to eq(:invalid_character)
      expect(ulid_module.normalize(123).failure).to eq(:invalid_character)
    end

    it "rejects UTF-16, UTF-32, dummy encodings, invalid UTF-8, and non-ASCII binary or ISO-8859-1" do
      [
        ("\u3131" * 26).encode("UTF-16BE"),
        ("\u3131" * 13).encode("UTF-16BE"),
        valid.upcase.encode("UTF-16BE"),
        valid.upcase.encode("UTF-16LE"),
        valid.upcase.encode("UTF-32BE"),
        valid.upcase.encode("ISO-2022-JP"),
        ("\xff" * 26).dup.force_encoding("UTF-8"),
        "#{valid[0, 25].upcase}\xff".dup.force_encoding("UTF-8"),
        "\xff".dup.force_encoding("UTF-8"),
        ("\xff" * 26).b,
        "#{valid[0, 25].upcase}\xff".b,
        ("\xc9" * 26).dup.force_encoding("ISO-8859-1")
      ].each do |input|
        expect(ulid_module.normalize(input).failure).to eq(:invalid_character)
      end
    end

    it "rejects Unicode case-folding attacks such as Kelvin sign" do
      expect(ulid_module.normalize("0#{"\u212A" * 25}").failure).to eq(:invalid_length)
      expect(ulid_module.normalize("#{"0" * 23}\u212A").failure).to eq(:invalid_character)
    end

    it "checks bytesize before downcasing oversized strings" do
      oversized = "A" * 100_000
      expect(oversized).not_to receive(:downcase)

      expect(ulid_module.normalize(oversized).failure).to eq(:invalid_length)
    end

    it "returns a frozen UTF-8 copy for US-ASCII and pure-ASCII binary uppercase inputs" do
      [valid.upcase.encode("US-ASCII"), valid.upcase.b].each do |input|
        normalized = ulid_module.normalize(input).value!
        expect(normalized).to eq(valid)
        expect(normalized).to be_frozen
        expect(normalized.encoding).to eq(Encoding::UTF_8)
      end
    end

    it "rejects Crockford ambiguous characters I, L, O, and U" do
      %w[I L O U i l o u].each do |char|
        expect(ulid_module.normalize("#{valid[0, 25]}#{char}").failure).to eq(:invalid_character)
      end
    end
  end

  describe ".time" do
    it "returns nil for an invalid ULID" do
      expect(ulid_module.time("nope")).to be_nil
    end

    it "returns nil without raising for non-UTF-8-compatible, invalid UTF-8, binary, and oversized inputs" do
      [
        ("\u3131" * 26).encode("UTF-16BE"),
        ("\u3131" * 13).encode("UTF-16BE"),
        valid.encode("UTF-16BE"),
        valid.encode("UTF-16LE"),
        valid.encode("UTF-32BE"),
        valid.encode("ISO-2022-JP"),
        ("\xff" * 26).dup.force_encoding("UTF-8"),
        "#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        "#{valid[0, 25]}\xff".b,
        "0" * 100_000
      ].each do |input|
        expect(ulid_module.time(input)).to be_nil
      end
    end

    it "reads the creation time from valid US-ASCII and pure-ASCII binary inputs" do
      expected = ulid_module.time(valid)

      expect(ulid_module.time(valid.encode("US-ASCII"))).to eq(expected)
      expect(ulid_module.time(valid.b)).to eq(expected)
    end

    it "decodes the frozen parsed copy instead of re-reading a mutable input" do
      mutating = Class.new(String) do
        def each_byte(&block)
          @calls = (@calls || 0) + 1
          return super if @calls == 1

          replace("!" * 26)
          super
        end
      end

      expect(ulid_module.time(mutating.new(valid))).to eq(ulid_module.time(valid))
      expect(ulid_module.to_bytes(mutating.new(valid))).to eq(ulid_module.to_bytes(valid))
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

    it "raises InvalidIdError in to_bytes for UTF-16BE, invalid UTF-8, binary, and oversized inputs" do
      [
        ("\u3131" * 26).encode("UTF-16BE"),
        ("\u3131" * 13).encode("UTF-16BE"),
        valid.encode("UTF-16BE"),
        valid.encode("UTF-16LE"),
        valid.encode("UTF-32BE"),
        valid.encode("ISO-2022-JP"),
        ("\xff" * 26).dup.force_encoding("UTF-8"),
        "#{valid[0, 25]}\xff".dup.force_encoding("UTF-8"),
        "#{valid[0, 25]}\xff".b,
        "0" * 100_000
      ].each do |input|
        expect { ulid_module.to_bytes(input) }.to raise_error(Mankai::ID::InvalidIdError)
      end
    end

    it "accepts arbitrary 16-byte binary in from_bytes and rejects 16-char UTF-16BE and non-Strings" do
      ["\xff".b * 16, "\x00\xff".b * 8].each do |raw|
        ulid = ulid_module.from_bytes(raw)
        expect(ulid).to be_frozen
        expect(ulid.encoding).to eq(Encoding::UTF_8)
        expect(ulid.bytesize).to eq(26)
      end

      expect { ulid_module.from_bytes(("a" * 16).encode("UTF-16BE")) }
        .to raise_error(Mankai::ID::InvalidIdError)
      expect { ulid_module.from_bytes(nil) }.to raise_error(Mankai::ID::InvalidIdError)
      expect { ulid_module.from_bytes(123) }.to raise_error(Mankai::ID::InvalidIdError)
    end
  end
end
