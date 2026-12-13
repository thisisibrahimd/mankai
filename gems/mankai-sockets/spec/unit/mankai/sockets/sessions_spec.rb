# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Sessions do
  subject(:sessions) { described_class.new }

  let(:session_class) { Struct.new(:id) }

  it "gives an identity at most max places when sessions claim at once" do
    gate = Queue.new
    claims = Array.new(50) do |i|
      Thread.new do
        gate.pop
        sessions.claim(session_class.new("s#{i}"), "user:1", 5)
      end
    end
    50.times { gate << true }
    expect(claims.map(&:value).count(true)).to eq(5)
    expect(sessions.for_identity("user:1").size).to eq(5)
  end

  it "frees the place when the session is removed" do
    first = session_class.new("a")
    expect(sessions.claim(first, "user:1", 1)).to be(true)
    expect(sessions.claim(session_class.new("b"), "user:1", 1)).to be(false)

    sessions.remove(first)
    expect(sessions.claim(session_class.new("c"), "user:1", 1)).to be(true)
  end

  it "finds sessions by the identity they claimed" do
    a = session_class.new("a")
    sessions.add(session_class.new("unclaimed"))
    sessions.claim(a, "user:1", 5)
    sessions.claim(session_class.new("b"), "user:2", 5)
    expect(sessions.for_identity("user:1")).to eq([a])
  end
end
