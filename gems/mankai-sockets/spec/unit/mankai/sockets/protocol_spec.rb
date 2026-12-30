# frozen_string_literal: true

require "json"

RSpec.describe Mankai::Sockets::Protocol do
  let(:invalid) { Mankai::Sockets::CloseCode::INVALID_FRAME }

  describe ".decode" do
    it "decodes every inbound type" do
      frames = {
        %({"type":"hello","token":"abc"}) => Mankai::Sockets::Frames::Hello,
        %({"type":"subscribe","id":"s1","channel":"chat","params":{"room":42}}) => Mankai::Sockets::Frames::Subscribe,
        %({"type":"unsubscribe","id":"s1"}) => Mankai::Sockets::Frames::Unsubscribe,
        %({"type":"action","id":"s1","name":"speak","data":{"body":"hi"},"ref":"r1"}) => Mankai::Sockets::Frames::Action,
        %({"type":"ping"}) => Mankai::Sockets::Frames::Ping,
        %({"type":"pong"}) => Mankai::Sockets::Frames::Pong
      }

      frames.each do |text, klass|
        expect(described_class.decode(text)).to be_success
        expect(described_class.decode(text).value!).to be_a(klass)
      end
    end

    it "symbolizes keys in params and data" do
      frame = described_class.decode(%({"type":"subscribe","id":"s1","channel":"chat","params":{"room":42}})).value!
      expect(frame.params).to eq(room: 42)
      frame = described_class.decode(%({"type":"action","id":"s1","name":"speak","data":{"body":"hi"}})).value!
      expect(frame.data).to eq(body: "hi")
    end

    it "rejects invalid input" do
      inputs = [
        "not json",
        %({"type":"nope"}),
        %({"type":"hello","extra":1}),
        %({"type":"subscribe","id":"s1","channel":"chat","extra":1}),
        %({"type":"subscribe","id":"s1","channel":"chat","params":"no"}),
        %({"type":"subscribe","id":"s1","channel":"chat","params":false}),
        %({"type":"subscribe","id":"s1","channel":"chat","params":null}),
        %({"type":"action","id":"s1","name":"speak","data":false}),
        %({"type":"action","id":"s1","name":"speak","data":null}),
        %({"type":"hello","token":false}),
        %({"type":"action","id":"s1","name":"speak","ref":false}),
        %({"type":"hello","token":42}),
        %({"type":"hello","token":"#{"a" * 2049}"}),
        %({"type":"action","id":"s1","name":"speak","ref":""}),
        %({"type":"ping","extra":1}),
        "not utf8 \xFF".b,
        %(["type"]),
        {}.to_json
      ]

      inputs.each { |text| expect(described_class.decode(text)).to eq(Dry::Monads::Failure(invalid)) }
    end

    it "rejects malformed UTF-8" do
      expect(described_class.decode("\xFF".b)).to eq(Dry::Monads::Failure(invalid))
    end
  end

  describe ".encode" do
    it "encodes every outbound type" do
      described_class::OUTBOUND.each do |type|
        expect(JSON.parse(described_class.encode(type))).to eq("type" => type)
      end
    end

    it "rejects unknown types" do
      expect { described_class.encode("nope") }.to raise_error(ArgumentError)
    end
  end

  describe ".encode_message" do
    it "embeds the broadcast payload as an object" do
      json = described_class.encode_message(id: "s1", stream_id: "chat:42", payload: %({"body":"hi"}))
      expect(JSON.parse(json)).to eq(
        "type" => "message", "id" => "s1", "stream_id" => "chat:42", "data" => {"body" => "hi"}
      )
    end

    it "matches encode for the same data" do
      data = {"body" => "hi"}
      expect(described_class.encode_message(id: "s1", stream_id: "chat:42", payload: JSON.generate(data)))
        .to eq(described_class.encode("message", id: "s1", stream_id: "chat:42", data: data))
    end
  end
end
