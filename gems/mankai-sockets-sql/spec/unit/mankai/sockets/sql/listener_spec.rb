# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Listener do
  subject(:listener) do
    described_class.new(
      db: DB, table: table, hashes: -> { hashes }, streams: ->(hash) { names[hash] },
      on_message: ->(broadcast) { received << broadcast }, polling_interval: 0.01,
      batch_size: 10, silence_polling: true, instrumenter: Mankai::Sockets::Instrumenter::NULL
    )
  end

  let(:table) { Mankai::Sockets::SQL::Backend::DEFAULT_TABLE }
  let(:names) { {Mankai::Sockets::SQL::Backend.stream_hash("chat:1") => "chat:1"} }
  let(:hashes) { [Mankai::Sockets::SQL::Backend.stream_hash("chat:1")] }
  let(:received) { [] }

  before { DB[table].delete }

  it "stays idle when no streams are watched" do
    hashes.clear
    listener.start
    sleep 0.05
    expect(received).to be_empty
  ensure
    listener.stop
  end

  it "polls only the subscribed hashes and delivers rows in id order" do
    listener.start
    id = DB[table].insert(
      stream_hash: hashes.first, stream: "chat:1", payload: "{}", created_at: Time.now.utc
    )
    DB[table].insert(
      stream_hash: 99_999, stream: "other", payload: "{}", created_at: Time.now.utc
    )
    sleep 0.1
    expect(received.map(&:id)).to eq([id])
  ensure
    listener.stop
  end

  def insert(stream)
    DB[table].insert(
      stream_hash: Mankai::Sockets::SQL::Backend.stream_hash(stream), stream: stream, payload: "{}",
      created_at: Time.now.utc
    )
  end

  it "does not replay messages published before a stream was watched" do
    names[Mankai::Sockets::SQL::Backend.stream_hash("chat:2")] = "chat:2"
    hashes.clear
    listener.start
    sleep 0.05
    insert("chat:1")
    sleep 0.05
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:1")
    sleep 0.05
    expect(received).to be_empty

    insert("chat:2")
    sleep 0.05
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:2")
    fresh = [insert("chat:1"), insert("chat:2")]
    sleep 0.1
    expect(received.map(&:id)).to eq(fresh)
  ensure
    listener.stop
  end

  it "delivers a message published right after a stream starts being watched" do
    hashes.clear
    listener.start
    sleep 0.05
    hashes << Mankai::Sockets::SQL::Backend.stream_hash("chat:1")
    id = insert("chat:1")
    sleep 0.1
    expect(received.map(&:id)).to eq([id])
  ensure
    listener.stop
  end

  it "keeps polling after an error" do
    errors = []
    broken = Object.new
    dataset = Object.new
    dataset.define_singleton_method(:get) { |_expr| 0 }
    dataset.define_singleton_method(:where) { |*_args| raise Sequel::Error, "temporary" }
    broken.define_singleton_method(:[]) { |_table| dataset }
    failing = described_class.new(
      db: broken, table: table, hashes: -> { hashes }, streams: ->(_hash) { nil },
      on_message: ->(_broadcast) {}, polling_interval: 0.01, batch_size: 10,
      silence_polling: true,
      instrumenter: Object.new.tap { |obj| obj.define_singleton_method(:instrument) { |*args| errors << args } }
    )
    failing.start
    sleep 0.1
    expect(errors).not_to be_empty
    expect(failing.instance_variable_get(:@thread)).to be_alive
  ensure
    failing.stop
  end
end
