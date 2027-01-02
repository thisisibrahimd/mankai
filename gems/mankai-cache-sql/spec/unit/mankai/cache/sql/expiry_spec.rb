# frozen_string_literal: true

RSpec.describe Mankai::Cache::SQL::Expiry do
  subject(:expiry) do
    described_class.new(
      dataset: dataset,
      max_age: 60,
      max_entries: 50,
      max_size: nil,
      batch_size: 2
    )
  end

  let(:dataset) { entries }
  let(:store) { Mankai::Cache::SQL::Store.new(db: DB, expiry: :inline, clock: clock) }
  let(:clock) { FakeClock.new }

  def hook_get(target, &after_get)
    wrapper = Class.new do
      def initialize(inner, after_get)
        @inner = inner
        @after_get = after_get
      end

      def get(*args)
        result = @inner.get(*args)
        @after_get.call(result)
        result
      end

      def respond_to_missing?(name, include_private = false)
        @inner.respond_to?(name, include_private) || super
      end

      def method_missing(name, *args, **kwargs, &block)
        @inner.public_send(name, *args, **kwargs, &block)
      end
    end
    wrapper.new(target, after_get)
  end

  describe "#estimated_entries" do
    it "never raises FloatDomainError or over-estimates when concurrent inserts advance ids between queries" do
      store.write("a", "1", expires_at: nil)
      store.write("b", "2", expires_at: nil)

      # Simulate concurrent inserts arriving between Query 1 (min/max) and Query 2 (sample_table)
      # so that sample_min == Query 1's last + 1 (which previously caused division by zero / Infinity).
      raced_dataset = hook_get(entries) do
        entries.delete
        5.times { |i| store.write("new_#{i}", "v", expires_at: nil) }
      end
      raced_expiry = described_class.new(
        dataset: raced_dataset, max_age: 60, max_entries: 50, max_size: nil, batch_size: 2
      )

      estimate = raced_expiry.estimated_entries
      expect(estimate).to be_a(Integer)
      expect(estimate).to be_between(0, 2)
    end

    it "does not over-evict when rows are inserted right after Query 1" do
      store.write("a", "1", expires_at: nil)
      store.write("b", "2", expires_at: nil)

      raced_dataset = hook_get(entries) do
        10.times { |i| store.write("burst_#{i}", "v", expires_at: nil) }
      end
      raced_expiry = described_class.new(
        dataset: raced_dataset, max_age: 60, max_entries: 50, max_size: nil, batch_size: 2
      )

      expect(raced_expiry.estimated_entries).to eq(2)
      expect(raced_expiry.over_limits?).to be(false)
    end

    it "returns 0 when the table is emptied between Query 1 and Query 2" do
      store.write("a", "1", expires_at: nil)
      store.write("b", "2", expires_at: nil)

      raced_dataset = hook_get(entries) { entries.delete }
      raced_expiry = described_class.new(
        dataset: raced_dataset, max_age: 60, max_entries: 50, max_size: nil, batch_size: 2
      )

      expect(raced_expiry.estimated_entries).to eq(0)
    end

    it "clamps density to 0.0..1.0 even on inconsistent sample stats" do
      store.write("a", "1", expires_at: nil)
      store.write("b", "2", expires_at: nil)
      sample = instance_double(Sequel::Dataset, get: [500, 10, 10])
      allow(expiry).to receive(:sample_table).and_return(sample)

      expect(expiry.estimated_entries).to eq(2)
    end
  end

  describe "#next_batch" do
    it "does not hold @mutex while querying the database" do
      6.times { |i| store.write("k#{i}", "v", expires_at: nil) }

      entered = Queue.new
      release = Queue.new
      first_call = true
      call_lock = Mutex.new

      allow(expiry).to receive(:ids_after).and_wrap_original do |original, cursor|
        should_block = call_lock.synchronize do
          if first_call
            first_call = false
            true
          else
            false
          end
        end

        if should_block
          entered << true
          release.pop
        end

        original.call(cursor)
      end

      t1 = Thread.new { expiry.call(clock.now) }
      entered.pop

      t2_done = Queue.new
      t2 = Thread.new do
        expiry.call(clock.now)
        t2_done << true
      end

      expect(t2_done.pop(timeout: 2)).to be(true)
      release << true
      t1.join(2)
      t2.join(2)
      expect(t1).not_to be_alive
    end

    it "walks all entries in order and wraps back to the beginning" do
      5.times { |i| store.write("k#{i}", "v", expires_at: nil) }
      clock.advance(120)

      expect(expiry.call(clock.now)).to eq(2)
      expect(expiry.call(clock.now)).to eq(2)
      expect(expiry.call(clock.now)).to eq(1)
      expect(expiry.call(clock.now)).to eq(0)
    end
  end
end
