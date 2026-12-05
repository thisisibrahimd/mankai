# frozen_string_literal: true

RSpec.describe Mankai::Sockets::Mailbox do
  let(:executor) do
    Class.new do
      def initialize
        @queue = Queue.new
        @thread = Thread.new { loop { @queue.pop.call } }
      end

      def post(&block)
        @queue << block
      end
    end.new
  end

  it "runs commands one at a time in arrival order" do
    mailbox = described_class.new(executor: executor)
    queue = Queue.new
    5.times { |i| mailbox.post { queue << i } }
    expect(5.times.map { queue.pop }).to eq([0, 1, 2, 3, 4])
  end

  it "starts a new drain after a command posted from inside a drain" do
    mailbox = described_class.new(executor: executor)
    queue = Queue.new
    mailbox.post do
      queue << :first
      mailbox.post { queue << :second }
    end
    expect(2.times.map { queue.pop }).to eq(%i[first second])
  end
end
