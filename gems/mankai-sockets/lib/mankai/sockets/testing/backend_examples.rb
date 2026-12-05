# frozen_string_literal: true

# Shared examples for the Backend contract:
#
#   require "mankai/sockets/testing/backend_examples"
#
#   RSpec.describe MyBackend do
#     subject(:backend) { MyBackend.new }
#
#     it_behaves_like "a mankai-sockets backend"
#   end
#
# @api public
# @since 0.1.0
RSpec.shared_examples "a mankai-sockets backend" do
  define_method(:wait_until) do |timeout: 2, &condition|
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until condition.call
      raise "condition not met within #{timeout}s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.01
    end
  end

  before { backend.start }
  after { backend.stop }

  it "delivers broadcasts with increasing ids" do
    received = []
    backend.subscribe("chat:1", ->(message) { received << message })
    ids = [
      backend.publish("chat:1", JSON.generate(body: "one")),
      backend.publish("chat:1", JSON.generate(body: "two"))
    ]
    expect(ids).to eq(ids.uniq.sort)
    wait_until { received.size == 2 }
    expect(received.map(&:stream)).to eq(["chat:1", "chat:1"])
    expect(received.map(&:payload)).to eq([JSON.generate(body: "one"), JSON.generate(body: "two")])
    expect(received.map(&:id)).to eq(received.map(&:id).uniq.sort)
  end

  it "stops delivering after unsubscribe" do
    received = []
    listener = ->(message) { received << message }
    backend.subscribe("chat:1", listener)
    backend.unsubscribe("chat:1", listener)
    backend.publish("chat:1", JSON.generate(body: "gone"))
    sleep 0.2
    expect(received).to be_empty
  end

  it "keeps streams separate and delivers to several listeners" do
    first = []
    second = []
    backend.subscribe("chat:1", ->(message) { first << message })
    backend.subscribe("chat:2", ->(message) { second << message })
    backend.subscribe("chat:1", ->(message) { first << message })
    backend.publish("chat:1", JSON.generate(body: "a"))
    backend.publish("chat:2", JSON.generate(body: "b"))
    wait_until { first.size == 2 && second.size == 1 }
    expect(first.map(&:payload)).to all(include("a"))
    expect(second.map(&:payload)).to eq([JSON.generate(body: "b")])
  end

  it "starts and stops idempotently" do
    expect { backend.start }.not_to raise_error
    expect { backend.stop }.not_to raise_error
  end
end
