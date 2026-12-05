# frozen_string_literal: true

RSpec.describe "value objects" do
  describe Mankai::Sockets::Stream do
    it "joins valid parts" do
      expect(described_class.of("chat", 42, :admins).name).to eq("chat:42:admins")
    end

    it "rejects invalid parts and names" do
      [[], [nil], [""], ["a:b"], [Object.new], [":"]].each do |parts|
        expect { described_class.of(*parts) }.to raise_error(ArgumentError)
      end
      expect { described_class.new(name: "mankai.control") }.to raise_error(ArgumentError)
      expect { described_class.new(name: "a" * 256) }.to raise_error(ArgumentError)
    end

    it "is frozen" do
      expect(described_class.of("chat")).to be_frozen
    end
  end

  describe Mankai::Sockets::Identity do
    it "requires a non-empty key" do
      expect(described_class.new(key: "user:1").key).to eq("user:1")
      expect { described_class.new(key: "") }.to raise_error(ArgumentError)
      expect { described_class.new(key: nil) }.to raise_error(ArgumentError)
    end
  end

  describe Mankai::Sockets::Subscription do
    it "uses with to replace streams" do
      subscription = described_class.new(id: "s1", channel: "chat", params: {room: 42})
      streams = [Mankai::Sockets::Stream.of("chat", 42)]
      expect(subscription.with(streams: streams).streams).to eq(streams)
    end
  end

  describe Mankai::Sockets::Limits do
    it "requires every limit to be positive" do
      values = {
        max_frame_size: 1, max_payload_size: 1, max_subscriptions: 1, max_buffered_bytes: 1,
        max_connections_per_identity: 1, hello_timeout: 1, heartbeat_interval: 1
      }
      expect(described_class.new(**values)).to be_frozen
      values.each_key do |key|
        expect { described_class.new(**values.merge(key => 0)) }.to raise_error(ArgumentError)
      end
    end
  end

  describe Mankai::Sockets::CloseCode do
    it "has the documented codes and reasons" do
      expect(described_class::INVALID_FRAME.code).to eq(4400)
      expect(described_class::UNAUTHORIZED.reason).to eq("unauthorized")
      expect(described_class::DUPLICATE_HELLO.code).to eq(4410)
      expect(described_class::SLOW_CONSUMER.code).to eq(4008)
      expect(described_class::GOING_AWAY.code).to eq(1001)
    end
  end
end
