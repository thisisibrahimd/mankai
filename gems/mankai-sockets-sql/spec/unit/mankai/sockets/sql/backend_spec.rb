# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Backend do
  subject(:backend) do
    described_class.new(
      db: DB, table: table, clock: clock, instrumenter: instrumenter,
      options: Mankai::Sockets::SQL::Options.call(trim: :inline, trim_every: 10_000),
      quiet_db: DB
    )
  end

  let(:table) { described_class::DEFAULT_TABLE }
  let(:clock) { SQLSocketsSpecHelpers::FakeClock.new }
  let(:instrumenter) { Mankai::Sockets::Instrumenter::NULL }

  before { DB[table].delete }

  it_behaves_like "a mankai-sockets backend"

  it "does not replay messages written before the listener started" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.publish("chat:1", JSON.generate(body: "old"))
    backend.start
    sleep 0.3
    expect(received).to be_empty
  ensure
    backend.stop
  end

  it "never delivers a colliding hash from another stream" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.start
    hash = described_class.stream_hash("chat:1")
    DB[table].insert(
      stream_hash: hash, stream: "collision", payload: JSON.generate(body: "no"),
      created_at: clock.call
    )
    DB[table].insert(
      stream_hash: hash, stream: "chat:1", payload: JSON.generate(body: "yes"),
      created_at: clock.call
    )
    sleep 0.3
    expect(received.map { |message| JSON.parse(message.payload)["body"] }).to eq(["yes"])
  ensure
    backend.stop
  end

  it "delivers to both streams when their hashes collide" do
    allow(described_class).to receive(:stream_hash).and_return(7)
    received = []
    backend.subscribe("chat:1", ->(message) { received << [:one, message.stream] })
    backend.subscribe("chat:2", ->(message) { received << [:two, message.stream] })
    backend.start
    backend.publish("chat:1", "{}")
    backend.publish("chat:2", "{}")
    sleep 0.3
    expect(received).to contain_exactly([:one, "chat:1"], [:two, "chat:2"])
  ensure
    backend.stop
  end

  it "hashes stream names on subscribe, not on every poll" do
    allow(described_class).to receive(:stream_hash).and_call_original
    backend.subscribe("chat:1", ->(_message) {})
    backend.subscribe("chat:2", ->(_message) {})
    backend.start
    calls = 0
    allow(described_class).to receive(:stream_hash) do |name|
      calls += 1
      Digest::SHA256.digest(name.to_s).unpack1("q>")
    end
    5.times do
      DB[table].insert(
        stream_hash: Digest::SHA256.digest("chat:1").unpack1("q>"), stream: "chat:1", payload: "{}",
        created_at: clock.call
      )
    end
    sleep 0.3
    expect(calls).to eq(0)
  ensure
    backend.stop
  end

  it "never delivers a message published inside a rolled-back transaction" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    backend.start
    DB.transaction do
      backend.publish("chat:1", JSON.generate(body: "rolled back"))
      raise Sequel::Rollback
    end
    sleep 0.3
    expect(received).to be_empty
  ensure
    backend.stop
  end

  it "joins its threads on stop" do
    backend.start
    thread = backend.instance_variable_get(:@listener).instance_variable_get(:@thread)
    backend.stop
    expect(thread).not_to be_alive
  end
end
