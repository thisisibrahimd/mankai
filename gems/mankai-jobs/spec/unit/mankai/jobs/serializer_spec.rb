# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Serializer do
  it "stringifies keys deeply and keeps JSON values" do
    expect(described_class.dump(id: 1, tags: ["a", {b: nil}], ok: true, ratio: 0.5))
      .to eq("id" => 1, "tags" => ["a", {"b" => nil}], "ok" => true, "ratio" => 0.5)
  end

  it "rejects values that do not round-trip, naming the path" do
    expect { described_class.dump(user: {created_at: Time.now}) }
      .to raise_error(Mankai::Jobs::SerializationError, /args\.user\.created_at is a Time/)
  end

  it "rejects symbol values and non-finite floats" do
    expect { described_class.dump(kind: :daily) }.to raise_error(Mankai::Jobs::SerializationError, /Symbol/)
    expect { described_class.dump(x: Float::NAN) }.to raise_error(Mankai::Jobs::SerializationError, /finite/)
  end

  it "requires a Hash" do
    expect { described_class.dump([1]) }.to raise_error(Mankai::Jobs::SerializationError, /must be a Hash/)
  end

  it "round-trips through JSON" do
    expect(described_class.decode(described_class.encode(a: [1, "x"]))).to eq("a" => [1, "x"])
  end

  it "does not freeze the caller's serializers array in place" do
    list = [Mankai::Jobs::Serializers::Date]
    serializer = described_class.new(list)

    expect(list).not_to be_frozen
    expect(serializer.serializers).to be_frozen
  end
end
