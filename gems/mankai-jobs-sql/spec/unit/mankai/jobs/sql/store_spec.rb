# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Store do
  let(:performed) { Queue.new }

  let(:echo_job) do
    log = performed
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 3
      config.backoff = 30
      config.jitter = 0
      define_method(:call) do |n:, outcome: "ok"|
        log << n
        case outcome
        when "ok" then Success(n)
        when "fail" then Failure(:nope)
        when "discard" then discard(:meh)
        end
      end
    end
  end

  let(:stack) { build_stack({"jobs.echo" => echo_job.new}) }
  let(:enqueuer) { stack.enqueuer }
  let(:store) { stack.store }

  def drain_performed
    Array.new(performed.size) { performed.pop }
  end

  describe "enqueuing" do
    it "makes due jobs ready and future jobs scheduled" do
      enqueuer.call("jobs.echo", {n: 1})
      enqueuer.call("jobs.echo", {n: 2}, wait: 60)

      expect(store.admin.counts).to include(ready: 1, scheduled: 1)
      record = DB[tables[:records]].order(:id).first
      expect(record).to include(job: "jobs.echo", queue: "default", attempts: 0)
      expect(JSON.parse(record[:args])).to eq("n" => 1)
    end

    it "enqueues many jobs in one transaction" do
      result = enqueuer.call_many([["jobs.echo", {n: 1}], ["jobs.echo", {n: 2}, {wait: 5}], ["jobs.echo", {n: 3}]])

      expect(result.value!.size).to eq(3)
      expect(store.admin.counts).to include(ready: 2, scheduled: 1)
    end

    describe "inside a caller's transaction" do
      it "joins it by default, so a rollback drops the job" do
        DB.transaction do
          enqueuer.call("jobs.echo", {n: 1})
          raise Sequel::Rollback
        end
        expect(count(:records)).to eq(0)
      end

      it "writes after commit with in_transaction: :after_commit" do
        stack = build_stack({"jobs.echo" => echo_job.new}, in_transaction: :after_commit)
        DB.transaction do
          stack.enqueuer.call("jobs.echo", {n: 1})
          expect(count(:records)).to eq(0)
        end
        expect(count(:ready)).to eq(1)
      end

      it "refuses with in_transaction: :raise" do
        stack = build_stack({"jobs.echo" => echo_job.new}, in_transaction: :raise)
        DB.transaction do
          expect(stack.enqueuer.call("jobs.echo", {n: 1}).failure.last.message).to match(/open transaction/)
        end
      end
    end
  end

  describe "claiming and finishing" do
    it "runs ready jobs and marks them finished" do
      enqueuer.call("jobs.echo", {n: 1})

      expect(work_off(stack).map(&:status)).to eq([:succeeded])
      expect(drain_performed).to eq([1])
      expect(store.admin.counts).to include(ready: 0, claimed: 0, finished: 1)
      expect(DB[tables[:records]].first).to include(outcome: "succeeded", attempts: 1)
    end

    it "deletes finished jobs when preserve_finished is false" do
      stack = build_stack({"jobs.echo" => echo_job.new}, preserve_finished: false)
      stack.enqueuer.call("jobs.echo", {n: 1})
      work_off(stack)

      expect(count(:records)).to eq(0)
    end

    it "schedules retries with backoff, then records the failure" do
      enqueuer.call("jobs.echo", {n: 1, outcome: "fail"})

      expect(work_off(stack).map(&:status)).to eq([:retry])
      expect(store.admin.counts).to include(ready: 0, scheduled: 1)
      expect(DB[tables[:scheduled]].first[:scheduled_at]).to eq(stack.clock.now + 30)

      expect(store.dispatch_scheduled).to eq(0)
      stack.clock.advance(30)
      expect(store.dispatch_scheduled).to eq(1)
      expect(work_off(stack).map(&:status)).to eq([:retry])
      stack.clock.advance(30)
      store.dispatch_scheduled
      expect(work_off(stack).map(&:status)).to eq([:failed])

      failed = store.admin.failed_jobs
      expect(failed.size).to eq(1)
      expect(failed.first).to include(attempts: 3)
      expect(failed.first[:error]).to include("message" => ":nope")
    end

    it "retries and discards failed jobs by hand" do
      enqueuer.call("jobs.echo", {n: 1, outcome: "fail"})
      enqueuer.call("jobs.echo", {n: 2, outcome: "fail"})
      DB[tables[:records]].update(attempts: 2)
      work_off(stack)
      first, second = DB[tables[:records]].order(:id).select_map(:id)

      expect(store.admin.retry_failed([first])).to eq(1)
      expect(store.admin.counts).to include(ready: 1, failed: 1)
      expect(store.admin.discard_failed([second])).to eq(1)
      expect(count(:records)).to eq(1)
    end

    it "retries and discards failed jobs by the job ids that job(id) and failed_jobs show" do
      first = enqueuer.call("jobs.echo", {n: 1, outcome: "fail"}).value!.id
      second = enqueuer.call("jobs.echo", {n: 2, outcome: "fail"}).value!.id
      enqueuer.call("jobs.echo", {n: 3})
      DB[tables[:records]].update(attempts: 2)
      work_off(stack)

      expect(store.admin.failed_jobs.map { |job| job[:uuid] }).to contain_exactly(first, second)
      expect(store.admin.retry_failed([first, "not-a-job"])).to eq(1)
      expect(store.admin.job(first)).to include(state: :ready)
      expect(store.admin.discard_failed([second])).to eq(1)
      expect(store.admin.job(second)).to be_nil
      expect(store.admin.retry_failed([])).to eq(0)
    end

    it "stores, runs, looks up, retries, and discards both prefixed ULID ids and legacy UUID ids" do
      prefixed_id = enqueuer.call("jobs.echo", {n: 1, outcome: "fail"}).value!.id
      expect(prefixed_id).to match(/\Ajob_[0-9a-hjkmnp-tv-z]{26}\z/)

      uuid_retry = "550e8400-e29b-41d4-a716-446655440000"
      uuid_discard = "550e8400-e29b-41d4-a716-446655440001"
      uuid_ok = "550e8400-e29b-41d4-a716-446655440002"
      uuids = [uuid_retry, uuid_discard, uuid_ok].each
      uuid_builder = Mankai::Jobs::EnvelopeBuilder.new(
        registry: stack.builder.registry, clock: stack.clock, id_generator: -> { uuids.next }
      )
      uuid_enqueuer = Mankai::Jobs::Enqueuer.new(builder: uuid_builder, backend: stack.backend)

      expect(uuid_enqueuer.call("jobs.echo", {n: 2, outcome: "fail"}).value!.id).to eq(uuid_retry)
      expect(uuid_enqueuer.call("jobs.echo", {n: 3, outcome: "fail"}).value!.id).to eq(uuid_discard)
      expect(uuid_enqueuer.call("jobs.echo", {n: 4}).value!.id).to eq(uuid_ok)

      expect(stack.backend.job(prefixed_id)).to include(id: prefixed_id, state: :ready)
      expect(stack.backend.job(uuid_retry)).to include(id: uuid_retry, state: :ready)

      DB[tables[:records]].where(uuid: [prefixed_id, uuid_retry, uuid_discard]).update(attempts: 2)
      work_off(stack)

      expect(stack.backend.job(uuid_ok)).to include(id: uuid_ok, state: :succeeded)
      expect(stack.backend.failed_jobs.map { |job| job[:uuid] }).to contain_exactly(
        prefixed_id, uuid_retry, uuid_discard
      )

      expect(stack.backend.retry_failed(prefixed_id, uuid_retry)).to eq(2)
      expect(stack.backend.job(prefixed_id)).to include(id: prefixed_id, state: :ready)
      expect(stack.backend.job(uuid_retry)).to include(id: uuid_retry, state: :ready)

      expect(stack.backend.discard_failed(uuid_discard)).to eq(1)
      expect(stack.backend.job(uuid_discard)).to be_nil
    end

    it "marks discarded jobs finished without a failure" do
      enqueuer.call("jobs.echo", {n: 1, outcome: "discard"})
      work_off(stack)

      expect(DB[tables[:records]].first).to include(outcome: "discarded")
      expect(count(:failed)).to eq(0)
    end

    it "only lets the claim holder finish a job" do
      enqueuer.call("jobs.echo", {n: 1})
      process_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      record = store.claim(["*"], 1, process_id).first

      store.release_claims(process_id)
      expect(store.finish(record, Mankai::Jobs::Outcome.succeeded(nil))).to be(false)
      expect(store.admin.counts).to include(ready: 1, finished: 0)
    end

    it "orders by queue list first, then priority" do
      enqueuer.call("jobs.echo", {n: 1}, queue: "background", priority: 0)
      enqueuer.call("jobs.echo", {n: 2}, queue: "realtime", priority: 9)
      enqueuer.call("jobs.echo", {n: 3}, queue: "realtime", priority: 1)

      work_off(stack, queues: %w[realtime background], limit: 3)
      expect(drain_performed).to eq([3, 2, 1])
    end

    it "matches queue prefixes, skips paused queues and does not take more than the limit" do
      %w[mail_low mail_high other].each_with_index { |queue, n| enqueuer.call("jobs.echo", {n: n}, queue: queue) }
      store.admin.pause("mail_high")

      expect(work_off(stack, queues: ["mail*"]).size).to eq(1)
      expect(drain_performed).to eq([0])

      store.admin.resume("mail_high")
      expect(work_off(stack, queues: ["*"], limit: 1).size).to eq(1)
      expect(count(:ready)).to eq(1)
    end

    it "does not hand the same job to two workers" do
      20.times { |n| enqueuer.call("jobs.echo", {n: n}) }
      claimed = Queue.new

      Array.new(4) { |index|
        Thread.new do
          process_id = store.processes.register(kind: :worker, name: "w#{index}", pid: 1, hostname: "h")
          5.times { store.claim(["*"], 2, process_id).each { claimed << _1.id } }
        end
      }.each(&:join)

      ids = Array.new(claimed.size) { claimed.pop }
      expect(ids.size).to eq(20)
      expect(ids.uniq.size).to eq(20)
    end
  end

  describe "processes" do
    it "rescues the claimed jobs of pruned and orphaned processes through their retry rules" do
      3.times { |n| enqueuer.call("jobs.echo", {n: n}) }
      stale = store.processes.register(kind: :worker, name: "stale", pid: 1, hostname: "h")
      store.claim(["*"], 2, stale)
      DB[tables[:claimed]].where(id: DB[tables[:claimed]].min(:id)).update(process_id: 999_999) # an orphan
      store.claim(["*"], 1, stale)
      stack.clock.advance(301)

      expect(store.processes.prune(alive_threshold: 300)).to eq(1)
      expect(store.rescue_orphaned_claims).to eq(1)

      # echo_job allows 3 attempts, so each lost run is retried, using up one attempt.
      expect(store.admin.failed_jobs).to be_empty
      expect(count(:scheduled)).to eq(3)
      expect(DB[tables[:records]].select_map(:attempts)).to all(eq(1))
      expect(count(:processes)).to eq(0)
    end

    it "puts the claimed jobs of a pruned process back through their retry rules" do
      retrying = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 2
        config.backoff = 30
        config.jitter = 0
        define_method(:call) { |**| Success() }
      end
      stack = build_stack({"jobs.r" => retrying.new})
      stack.enqueuer.call("jobs.r", {})
      stale = stack.store.processes.register(kind: :worker, name: "stale", pid: 1, hostname: "h")
      stack.store.claim(["*"], 1, stale)
      stack.clock.advance(301)

      expect(stack.store.processes.prune(alive_threshold: 300)).to eq(1)
      expect(count(:scheduled)).to eq(1)
      expect(DB[tables[:records]].get(:attempts)).to eq(1)

      stack.clock.advance(30)
      stack.store.dispatch_scheduled
      expect(work_off(stack).map(&:status)).to eq([:succeeded])
    end

    it "releases claims when a process deregisters gracefully" do
      enqueuer.call("jobs.echo", {n: 1})
      process_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      store.claim(["*"], 1, process_id)

      store.processes.deregister(process_id)
      expect(store.admin.counts).to include(ready: 1, claimed: 0)
    end
  end

  describe "recurring runs" do
    it "enqueues a task once per run time" do
      envelope = stack.builder.call("jobs.echo", {n: 1}).value!
      again = stack.builder.call("jobs.echo", {n: 1}).value!
      run_at = Time.utc(2026, 1, 1, 7)

      expect(store.push_recurring(envelope, task_key: "digest", run_at: run_at)).to be(true)
      expect(store.push_recurring(again, task_key: "digest", run_at: run_at)).to be(false)
      expect(count(:records)).to eq(1)
    end
  end

  describe "#clear_finished" do
    it "deletes finished jobs older than the cutoff" do
      enqueuer.call("jobs.echo", {n: 1})
      enqueuer.call("jobs.echo", {n: 2})
      work_off(stack)
      enqueuer.call("jobs.echo", {n: 3})

      expect(store.admin.clear_finished(older_than: stack.clock.now + 1, batch_size: 1)).to eq(2)
      expect(count(:records)).to eq(1)
    end
  end
end
