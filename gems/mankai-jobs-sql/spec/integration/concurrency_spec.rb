# frozen_string_literal: true

RSpec.describe "SQL concurrency controls" do
  let(:job_class) do
    Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 2, key: :account_id, duration: 60}
      def call(account_id:, n:)
        Success(n)
      end
    end
  end

  let(:discarding_job) do
    Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 1, duration: 60, on_conflict: :discard}
      def call(n:)
        Success(n)
      end
    end
  end

  let(:stack) { build_stack({"jobs.limited" => job_class.new, "jobs.single" => discarding_job.new}) }
  let(:store) { stack.store }

  it "lets `limit` jobs per key run, blocks the rest, and unblocks as jobs finish" do
    4.times { |n| stack.enqueuer.call("jobs.limited", {account_id: 1, n: n}) }
    stack.enqueuer.call("jobs.limited", {account_id: 2, n: 9})

    expect(store.admin.counts).to include(ready: 3, blocked: 2)

    process_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
    first = store.claim(["*"], 1, process_id).first
    store.finish(first, Mankai::Jobs::Outcome.succeeded(nil))
    expect(store.admin.counts).to include(ready: 3, blocked: 1)

    expect(work_off(stack).size).to eq(3)
    expect(store.admin.counts).to include(ready: 1, blocked: 0)
    expect(work_off(stack).size).to eq(1)
    expect(store.admin.counts).to include(finished: 5)
    expect(DB[tables[:semaphores]].where(key: "jobs.limited/1").get(:value)).to eq(2)
  end

  it "discards conflicting jobs with on_conflict: :discard" do
    3.times { |n| stack.enqueuer.call("jobs.single", {n: n}) }

    expect(store.admin.counts).to include(ready: 1, blocked: 0)
    expect(DB[tables[:records]].where(outcome: "discarded").count).to eq(2)
  end

  it "unblocks jobs after their semaphore expires (lost release)" do
    3.times { |n| stack.enqueuer.call("jobs.limited", {account_id: 1, n: n}) }
    process_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
    store.claim(["*"], 2, process_id)
    DB[tables[:claimed]].delete # simulate jobs that vanished without releasing

    expect(store.concurrency_maintenance).to eq(0)
    stack.clock.advance(61)
    expect(store.concurrency_maintenance).to eq(1)
    expect(store.admin.counts).to include(ready: 1, blocked: 0)
  end

  it "keeps the slot when a claimed job is released, and frees it after a retry" do
    retrying = Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 1, duration: 60}
      config.max_attempts = 2
      def call(n:)
        Failure(:again)
      end
    end
    stack = build_stack({"jobs.retrying" => retrying.new})
    2.times { |n| stack.enqueuer.call("jobs.retrying", {n: n}) }

    process_id = stack.store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
    stack.store.claim(["*"], 1, process_id)
    stack.store.release_claims(process_id)
    expect(stack.store.admin.counts).to include(ready: 1, blocked: 1)

    expect(work_off(stack).map(&:status)).to eq([:retry])
    expect(stack.store.admin.counts).to include(ready: 1, scheduled: 1, blocked: 0)
  end

  it "does not release a semaphore or unblock waiting jobs when a stale finish is rejected" do
    single_slot = Class.new(Mankai::Jobs::Job) do
      config.concurrency = {limit: 1, key: :account_id, duration: 60}
      config.transactional = true
      def call(account_id:, n:)
        Success([account_id, n])
      end
    end
    stack = build_stack({"jobs.slot" => single_slot.new})
    2.times { |n| stack.enqueuer.call("jobs.slot", {account_id: 1, n: n}) }

    expect(stack.store.admin.counts).to include(ready: 1, blocked: 1)
    expect(DB[tables[:semaphores]].where(key: "jobs.slot/1").get(:value)).to eq(0)

    worker_a = stack.store.processes.register(kind: :worker, name: "wa", pid: 1, hostname: "h")
    worker_b = stack.store.processes.register(kind: :worker, name: "wb", pid: 2, hostname: "h")
    record_a = stack.store.claim(["*"], 1, worker_a).first
    stack.store.release_claims(worker_a)
    record_b = stack.store.claim(["*"], 1, worker_b).first

    expect(stack.store.finish(record_a, Mankai::Jobs::Outcome.succeeded(nil))).to be(false)
    expect(DB[tables[:semaphores]].where(key: "jobs.slot/1").get(:value)).to eq(0)
    expect(stack.store.admin.counts).to include(claimed: 1, blocked: 1, ready: 0, finished: 0)

    outcome, finished = stack.store.finish_within_transaction(record_a) { stack.runner.call(record_a.to_envelope) }
    expect([outcome, finished]).to eq([nil, false])
    expect(DB[tables[:semaphores]].where(key: "jobs.slot/1").get(:value)).to eq(0)
    expect(stack.store.admin.counts).to include(claimed: 1, blocked: 1, ready: 0, finished: 0)

    expect(stack.store.finish(record_b, Mankai::Jobs::Outcome.succeeded(nil))).to be(true)
    expect(stack.store.admin.counts).to include(claimed: 0, blocked: 0, ready: 1, finished: 1)
  end
end
