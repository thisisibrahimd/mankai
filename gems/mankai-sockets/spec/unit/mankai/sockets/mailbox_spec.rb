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
    expect(Array.new(5) { queue.pop }).to eq([0, 1, 2, 3, 4])
  end

  it "starts a new drain after a command posted from inside a drain" do
    mailbox = described_class.new(executor: executor)
    queue = Queue.new
    mailbox.post do
      queue << :first
      mailbox.post { queue << :second }
    end
    expect(Array.new(2) { queue.pop }).to eq(%i[first second])
  end

  it "continues draining queued and future tasks after a task raises" do
    errors = []
    safe_executor = Mankai::Sockets::Executor.new(threads: 1, on_error: ->(error) { errors << error })
    mailbox = described_class.new(executor: safe_executor)
    queue = Queue.new

    mailbox.post { raise "boom" }
    mailbox.post { queue << :second }
    expect(queue.pop).to eq(:second)

    mailbox.post { queue << :third }
    expect(queue.pop).to eq(:third)
    expect(errors.map(&:message)).to eq(["boom"])
  ensure
    safe_executor&.shutdown(1)
  end

  it "never runs two drains concurrently when post races between next_task returning nil and ensure" do
    pool = Mankai::Sockets::Executor.new(threads: 4, on_error: ->(error) { raise error })
    mailbox = described_class.new(executor: pool)
    state_mutex = Mutex.new
    active = 0
    max_active = 0
    worker2_entered = Queue.new
    release_worker2 = Queue.new
    done = Queue.new
    raced = false

    allow(mailbox).to receive(:next_task).and_wrap_original do |original|
      task, resumed = original.call
      if task.nil? && !raced
        raced = true
        mailbox.post do
          state_mutex.synchronize do
            active += 1
            max_active = [max_active, active].max
          end
          worker2_entered << true
          release_worker2.pop
          state_mutex.synchronize { active -= 1 }
          done << :second
        end
        worker2_entered.pop
        # Post a third task right before Worker 1 enters ensure. If Worker 1 clears @running or
        # reschedules a duplicate drain, Worker 3 would run concurrently with Worker 2.
        mailbox.post do
          state_mutex.synchronize do
            active += 1
            max_active = [max_active, active].max
          end
          state_mutex.synchronize { active -= 1 }
          done << :third
        end
      end
      [task, resumed]
    end

    mailbox.post { done << :first }
    expect(done.pop(timeout: 2)).to eq(:first)
    release_worker2 << true
    expect(done.pop(timeout: 2)).to eq(:second)
    expect(done.pop(timeout: 2)).to eq(:third)
    expect(max_active).to eq(1)
  ensure
    pool&.shutdown(2)
  end

  it "pauses at high_water, resumes at low_water, and rejects post_bounded over max_bytes" do
    events = Queue.new
    entered = Queue.new
    release = Queue.new
    done = Queue.new
    mailbox = described_class.new(
      executor: executor,
      high_water: 100,
      low_water: 40,
      on_high_water: -> { events << :paused },
      on_low_water: -> { events << :resumed }
    )

    mailbox.post(bytes: 10) do
      entered << true
      release.pop
      done << :first
    end
    entered.pop

    expect(mailbox.post(bytes: 60) { done << :second }).to be(true)
    expect(mailbox).not_to be_paused
    expect(mailbox.post(bytes: 40) { done << :third }).to be(true)
    expect(mailbox).to be_paused
    expect(events.pop(timeout: 2)).to eq(:paused)

    expect(mailbox.post_bounded(bytes: 10, max_bytes: 100) { done << :dropped }).to be(false)

    release << true
    expect(events.pop(timeout: 2)).to eq(:resumed)
    expect(Array.new(3) { done.pop(timeout: 2) }).to eq(%i[first second third])
    expect(mailbox).not_to be_paused
    expect(mailbox.queued_bytes).to eq(0)
  end

  it "still schedules draining if on_high_water raises on the first post" do
    done = Queue.new
    mailbox = described_class.new(
      executor: executor,
      high_water: 10,
      on_high_water: -> { raise "high water boom" }
    )

    expect { mailbox.post(bytes: 20) { done << :ran } }.to raise_error("high water boom")
    expect(done.pop(timeout: 2)).to eq(:ran)
  end

  it "still runs the popped task and recovers if on_low_water raises" do
    errors = []
    safe_executor = Mankai::Sockets::Executor.new(threads: 1, on_error: ->(error) { errors << error })
    entered = Queue.new
    release = Queue.new
    done = Queue.new
    mailbox = described_class.new(
      executor: safe_executor,
      high_water: 10,
      low_water: 5,
      on_low_water: -> { raise "low water boom" }
    )

    mailbox.post(bytes: 1) do
      entered << true
      release.pop
      done << :first
    end
    entered.pop
    mailbox.post(bytes: 20) { done << :second }
    mailbox.post(bytes: 1) { done << :third }
    release << true

    expect(Array.new(3) { done.pop(timeout: 2) }).to eq(%i[first second third])
    expect(errors.map(&:message)).to eq(["low water boom"])
  ensure
    safe_executor&.shutdown(1)
  end

  it "resets @running if executor.post raises so later posts can still drain" do
    fail_once = true
    real_executor = executor
    flaky_executor = Object.new
    flaky_executor.define_singleton_method(:post) do |&block|
      if fail_once
        fail_once = false
        raise "executor full"
      end
      real_executor.post(&block)
    end
    done = Queue.new
    mailbox = described_class.new(executor: flaky_executor)

    expect { mailbox.post { done << :first } }.to raise_error("executor full")
    mailbox.post { done << :second }
    expect(Array.new(2) { done.pop(timeout: 2) }).to eq(%i[first second])
  end
end
