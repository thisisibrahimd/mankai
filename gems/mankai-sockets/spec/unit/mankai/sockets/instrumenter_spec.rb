# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Instrumenter do
  it "registers each event only once under concurrent threads" do
    calls = 0
    mutex = Mutex.new
    barrier = Queue.new
    release = Queue.new

    bus = Object.new
    bus.define_singleton_method(:register_event) do |_id|
      mutex.synchronize { calls += 1 }
    end
    bus.define_singleton_method(:instrument) do |_id, _payload = {}, &block|
      block&.call
    end

    instrumenter = described_class.new(bus)
    initial_calls = calls

    threads = Array.new(6) do
      Thread.new do
        barrier << true
        release.pop
        instrumenter.instrument(:custom_concurrent_event)
      end
    end

    6.times { barrier.pop }
    6.times { release << true }
    threads.each(&:join)

    expect(calls - initial_calls).to eq(1)
  end
end
