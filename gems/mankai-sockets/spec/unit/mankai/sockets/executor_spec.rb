# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Executor do
  it "runs jobs in order and in parallel across workers" do
    executor = described_class.new(threads: 2, on_error: ->(_e) {})
    queue = Queue.new
    executor.post { queue << :a }
    executor.post { queue << :b }
    expect(Array.new(2) { queue.pop }).to contain_exactly(:a, :b)
    executor.shutdown(1)
  end

  it "reports errors without killing workers" do
    errors = []
    executor = described_class.new(threads: 1, on_error: ->(e) { errors << e })
    queue = Queue.new
    executor.post { raise "boom" }
    executor.post { queue << :still_working }
    expect(queue.pop).to eq(:still_working)
    expect(errors.first.message).to eq("boom")
    executor.shutdown(1)
  end
end
