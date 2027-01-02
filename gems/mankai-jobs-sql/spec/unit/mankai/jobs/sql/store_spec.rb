# frozen_string_literal: true

require "dry/monitor"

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
          expect(stack.enqueuer.call("jobs.echo", {n: 1}).failure.last.message).to include("open transaction")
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

  describe "claim ownership enforcement" do
    let(:succeeded) { Mankai::Jobs::Outcome.succeeded(nil) }

    def register_worker(name)
      store.processes.register(kind: :worker, name: name, pid: Process.pid, hostname: "h")
    end

    it "rejects stale finish after release and re-claim by another worker" do
      enqueuer.call("jobs.echo", {n: 1})
      worker_a = register_worker("worker-a")
      worker_b = register_worker("worker-b")

      record_a = store.claim(["*"], 1, worker_a).first
      expect(record_a).to have_attributes(process_id: worker_a, claim_id: a_kind_of(Integer))

      store.release_claims(worker_a)
      record_b = store.claim(["*"], 1, worker_b).first
      expect(record_b.claim_id).not_to eq(record_a.claim_id)
      expect(record_b.process_id).to eq(worker_b)

      expect(store.finish(record_a, succeeded)).to be(false)
      expect(store.finish(record_a, succeeded, process_id: worker_a, claim_id: record_a.claim_id)).to be(false)
      expect(DB[tables[:claimed]].first).to include(id: record_b.claim_id, job_id: record_b.id, process_id: worker_b)
      expect(store.admin.counts).to include(claimed: 1, finished: 0, ready: 0)
      expect(DB[tables[:records]].where(id: record_b.id).get(:outcome)).to be_nil

      expect(store.finish(record_b, succeeded)).to be(true)
      expect(store.admin.counts).to include(claimed: 0, finished: 1)
    end

    it "rejects stale finish after re-claim by the same process_id (ABA claim_id check)" do
      enqueuer.call("jobs.echo", {n: 1})
      worker = register_worker("worker-a")

      first_claim = store.claim(["*"], 1, worker).first
      store.release_claims(worker)
      second_claim = store.claim(["*"], 1, worker).first

      expect(second_claim.process_id).to eq(worker)
      expect(second_claim.claim_id).not_to eq(first_claim.claim_id)

      expect(store.finish(first_claim, succeeded)).to be(false)
      expect(store.finish(first_claim, succeeded, process_id: worker, claim_id: first_claim.claim_id)).to be(false)
      expect(DB[tables[:claimed]].first).to include(id: second_claim.claim_id, process_id: worker)
      expect(store.admin.counts).to include(claimed: 1, finished: 0)

      expect(store.finish(second_claim, succeeded)).to be(true)
      expect(store.admin.counts).to include(claimed: 0, finished: 1)
    end

    it "rejects stale finish after the claim was pruned, re-dispatched, and re-claimed" do
      enqueuer.call("jobs.echo", {n: 1})
      worker_a = register_worker("worker-a")
      record_a = store.claim(["*"], 1, worker_a).first

      stack.clock.advance(301)
      expect(store.processes.prune(alive_threshold: 300)).to eq(1)
      stack.clock.advance(30)
      expect(store.dispatch_scheduled).to eq(1)

      worker_b = register_worker("worker-b")
      record_b = store.claim(["*"], 1, worker_b).first

      expect(store.finish(record_a, succeeded)).to be(false)
      expect(DB[tables[:claimed]].first).to include(id: record_b.claim_id, process_id: worker_b)
      expect(store.admin.counts).to include(claimed: 1, finished: 0)

      expect(store.finish(record_b, succeeded)).to be(true)
      expect(store.admin.counts).to include(claimed: 0, finished: 1)
    end

    it "returns false when the claim row no longer exists" do
      enqueuer.call("jobs.echo", {n: 1})
      worker = register_worker("worker-a")
      record = store.claim(["*"], 1, worker).first
      DB[tables[:claimed]].where(id: record.claim_id).delete

      expect(store.finish(record, succeeded)).to be(false)
      expect(store.finish(record, succeeded, process_id: worker, claim_id: record.claim_id)).to be(false)
      expect(store.admin.counts).to include(claimed: 0, finished: 0)
    end

    it "rejects explicit wrong process_id including nil against a live worker claim" do
      enqueuer.call("jobs.echo", {n: 1})
      worker_a = register_worker("worker-a")
      worker_b = register_worker("worker-b")
      record = store.claim(["*"], 1, worker_a).first

      expect(store.finish(record, succeeded, process_id: worker_b)).to be(false)
      expect(store.finish(record, succeeded, process_id: nil)).to be(false)
      expect(DB[tables[:claimed]].first).to include(id: record.claim_id, process_id: worker_a)
      expect(store.admin.counts).to include(claimed: 1, finished: 0)
    end

    it "remains backward compatible with manual Record.new(row) without claim metadata" do
      enqueuer.call("jobs.echo", {n: 1})
      worker = register_worker("worker-a")
      store.claim(["*"], 1, worker)

      manual = Mankai::Jobs::SQL::Record.new(DB[tables[:records]].first)
      expect(store.finish(manual, succeeded)).to be(true)
      expect(store.admin.counts).to include(claimed: 0, finished: 1)
    end

    it "does not steal a live worker's claim during a release_claims TOCTOU race" do
      enqueuer.call("jobs.echo", {n: 1})
      stale_pid = register_worker("stale")
      live_pid = register_worker("live")
      record = store.claim(["*"], 1, stale_pid).first

      live_claim_id = nil
      swapped = false
      allow(store).to receive(:transaction).and_wrap_original do |original, **kwargs, &block|
        unless swapped
          swapped = true
          DB[tables[:claimed]].where(id: record.claim_id).delete
          live_claim_id = DB[tables[:claimed]].insert(
            job_id: record.id, process_id: live_pid, created_at: stack.clock.now
          )
        end
        original.call(**kwargs, &block)
      end

      expect(store.release_claims(stale_pid)).to eq(0)
      expect(DB[tables[:claimed]].first).to include(id: live_claim_id, job_id: record.id, process_id: live_pid)
      expect(count(:ready)).to eq(0)
    end

    it "does not steal a newer claim for the same process_id during a release_claims TOCTOU race" do
      enqueuer.call("jobs.echo", {n: 1})
      stale_pid = register_worker("stale")
      record = store.claim(["*"], 1, stale_pid).first

      newer_claim_id = nil
      swapped = false
      allow(store).to receive(:transaction).and_wrap_original do |original, **kwargs, &block|
        unless swapped
          swapped = true
          DB[tables[:claimed]].where(id: record.claim_id).delete
          newer_claim_id = DB[tables[:claimed]].insert(
            job_id: record.id, process_id: stale_pid, created_at: stack.clock.now
          )
        end
        original.call(**kwargs, &block)
      end

      expect(store.release_claims(stale_pid)).to eq(0)
      expect(DB[tables[:claimed]].first).to include(id: newer_claim_id, job_id: record.id, process_id: stale_pid)
      expect(count(:ready)).to eq(0)
    end

    it "skips rescuer and leaves live claim intact when re-claimed before rescue iteration" do
      rescuer_calls = []
      custom_stack = build_stack(
        {"jobs.echo" => echo_job.new},
        rescuer: lambda { |envelope, error|
          rescuer_calls << envelope.id
          Mankai::Jobs::Outcome.failed(envelope, Mankai::Jobs::ErrorInfo.from_exception(error))
        }
      )
      custom_stack.enqueuer.call("jobs.echo", {n: 1})
      dead_pid = custom_stack.store.processes.register(kind: :worker, name: "dead", pid: 1, hostname: "h")
      live_pid = custom_stack.store.processes.register(kind: :worker, name: "live", pid: 2, hostname: "h")
      dead_record = custom_stack.store.claim(["*"], 1, dead_pid).first

      live_claim_id = nil
      claimed_table = DB[tables[:claimed]]
      allow(custom_stack.store).to receive(:rescue_claims).and_wrap_original do |original, scope, err|
        racing_scope = Object.new
        racing_scope.define_singleton_method(:select_map) do |*args|
          rows = scope.select_map(*args)
          claimed_table.where(id: dead_record.claim_id).delete
          live_claim_id = claimed_table.insert(
            job_id: dead_record.id, process_id: live_pid, created_at: custom_stack.clock.now
          )
          rows
        end
        original.call(racing_scope, err)
      end

      error = Mankai::Jobs::ProcessMissingError.new("dead")
      expect(custom_stack.store.rescue_claims_of(dead_pid, error)).to eq(0)
      expect(rescuer_calls).to be_empty
      expect(DB[tables[:claimed]].first).to include(id: live_claim_id, job_id: dead_record.id, process_id: live_pid)
      expect(count(:failed)).to eq(0)
      expect(count(:scheduled)).to eq(0)
    end

    it "does not steal a live claim when re-claimed during rescuer execution" do
      live_pid = nil
      dead_record = nil
      live_claim_id = nil
      rescuer_calls = 0

      custom_stack = build_stack(
        {"jobs.echo" => echo_job.new},
        rescuer: lambda { |envelope, error|
          rescuer_calls += 1
          DB[tables[:claimed]].where(id: dead_record.claim_id).delete
          live_claim_id = DB[tables[:claimed]].insert(
            job_id: dead_record.id, process_id: live_pid, created_at: Time.utc(2026, 1, 1, 12)
          )
          Mankai::Jobs::Outcome.failed(envelope, Mankai::Jobs::ErrorInfo.from_exception(error))
        }
      )
      custom_stack.enqueuer.call("jobs.echo", {n: 1})
      dead_pid = custom_stack.store.processes.register(kind: :worker, name: "dead", pid: 1, hostname: "h")
      live_pid = custom_stack.store.processes.register(kind: :worker, name: "live", pid: 2, hostname: "h")
      dead_record = custom_stack.store.claim(["*"], 1, dead_pid).first

      error = Mankai::Jobs::ProcessMissingError.new("dead")
      expect(custom_stack.store.rescue_claims_of(dead_pid, error)).to eq(0)
      expect(rescuer_calls).to eq(1)
      expect(DB[tables[:claimed]].first).to include(id: live_claim_id, job_id: dead_record.id, process_id: live_pid)
      expect(count(:failed)).to eq(0)
      expect(count(:scheduled)).to eq(0)
    end

    it "rescues process_id: nil orphans normally and refuses to steal when re-claimed mid-rescue" do
      enqueuer.call("jobs.echo", {n: 1})
      worker = register_worker("worker")
      record = store.claim(["*"], 1, worker).first
      DB[tables[:claimed]].where(id: record.claim_id).update(process_id: nil)

      expect(store.rescue_orphaned_claims).to eq(1)
      expect(count(:claimed)).to eq(0)
      expect(count(:scheduled)).to eq(1)

      # Now test mid-rescue re-claim of a process_id: nil orphan
      live_pid = nil
      orphan_record = nil
      live_claim_id = nil
      custom_stack = build_stack(
        {"jobs.echo" => echo_job.new},
        rescuer: lambda { |envelope, error|
          DB[tables[:claimed]].where(id: orphan_record.claim_id).delete
          live_claim_id = DB[tables[:claimed]].insert(
            job_id: orphan_record.id, process_id: live_pid, created_at: Time.utc(2026, 1, 1, 12)
          )
          Mankai::Jobs::Outcome.failed(envelope, Mankai::Jobs::ErrorInfo.from_exception(error))
        }
      )
      custom_stack.enqueuer.call("jobs.echo", {n: 2})
      live_pid = custom_stack.store.processes.register(kind: :worker, name: "live", pid: 2, hostname: "h")
      orphan_record = custom_stack.store.claim(["*"], 1, live_pid).first
      DB[tables[:claimed]].where(id: orphan_record.claim_id).update(process_id: nil)

      expect(custom_stack.store.rescue_orphaned_claims).to eq(0)
      expect(DB[tables[:claimed]].first).to include(
        id: live_claim_id, job_id: orphan_record.id, process_id: live_pid
      )
      expect(count(:failed)).to eq(0)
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

  describe "#finish JSON encoding resilience" do
    it "records failures with binary or invalid-UTF-8 exception messages without crashing" do
      enqueuer.call("jobs.echo", {n: 1})
      worker_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      record = store.claim(["*"], 1, worker_id).first

      error = Mankai::Jobs::ErrorInfo.new(
        class_name: "RuntimeError",
        message: "bad \xFF\xFE bytes".b,
        backtrace: ["line \xFF".dup.force_encoding(Encoding::UTF_8)]
      )
      outcome = Mankai::Jobs::Outcome.failed(record.to_envelope, error)

      expect(store.finish(record, outcome, process_id: worker_id, claim_id: record.claim_id)).to be(true)
      expect(count(:claimed)).to eq(0)
      expect(count(:failed)).to eq(1)
      stored = JSON.parse(DB[tables[:failed]].first[:error])
      expect(stored["message"]).to include("bad ")
    end

    it "finishes succeeded jobs cleanly and emits output_dropped when output is not JSON-encodable" do
      notifications = Dry::Monitor::Notifications.new(:test)
      notifications.register_event(:"mankai.jobs.sql.output_dropped")
      dropped = []
      notifications.subscribe(:"mankai.jobs.sql.output_dropped") { |event| dropped << event.payload }
      observed = build_stack({"jobs.echo" => echo_job.new}, instrumenter: Mankai::Jobs::Instrumenter.new(notifications))

      observed.enqueuer.call("jobs.echo", {n: 2})
      worker_id = observed.store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      record = observed.store.claim(["*"], 1, worker_id).first

      outcome = Mankai::Jobs::Outcome.succeeded(record.to_envelope, output: {"raw" => "\xFF\xFE".b})

      expect(observed.store.finish(record, outcome, process_id: worker_id, claim_id: record.claim_id)).to be(true)
      expect(count(:claimed)).to eq(0)
      row = DB[tables[:records]].where(id: record.id).first
      expect(row[:outcome]).to eq("succeeded")
      expect(row[:output]).to be_nil
      expect(dropped.last).to include(job: "jobs.echo", id: record.uuid, bytes: nil)
    end

    it "drops cyclic and invalid-UTF-8 custom #to_json outputs without aborting #finish" do
      notifications = Dry::Monitor::Notifications.new(:test)
      notifications.register_event(:"mankai.jobs.sql.output_dropped")
      dropped = []
      notifications.subscribe(:"mankai.jobs.sql.output_dropped") { |event| dropped << event.payload }
      observed = build_stack({"jobs.echo" => echo_job.new}, instrumenter: Mankai::Jobs::Instrumenter.new(notifications))

      worker_id = observed.store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")

      cyclic = {}
      cyclic["self"] = cyclic
      observed.enqueuer.call("jobs.echo", {n: 4})
      first_record = observed.store.claim(["*"], 1, worker_id).first
      expect(
        observed.store.finish(
          first_record,
          Mankai::Jobs::Outcome.succeeded(first_record.to_envelope, output: cyclic),
          process_id: worker_id, claim_id: first_record.claim_id
        )
      ).to be(true)

      bad_obj = Object.new
      bad_obj.define_singleton_method(:to_json) { |*| "\"\xFF\xFE\"".b }
      observed.enqueuer.call("jobs.echo", {n: 5})
      second_record = observed.store.claim(["*"], 1, worker_id).first
      expect(
        observed.store.finish(
          second_record,
          Mankai::Jobs::Outcome.succeeded(second_record.to_envelope, output: {"x" => bad_obj}),
          process_id: worker_id, claim_id: second_record.claim_id
        )
      ).to be(true)

      expect(count(:claimed)).to eq(0)
      expect(dropped.size).to eq(2)
      expect(dropped.map { |entry| entry[:bytes] }).to eq([nil, nil])
    end

    it "schedules retries cleanly when metadata contains binary or invalid-UTF-8 values" do
      enqueuer.call("jobs.echo", {n: 3})
      worker_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      record = store.claim(["*"], 1, worker_id).first

      outcome = Mankai::Jobs::Outcome.retry(
        record.to_envelope, nil,
        at: stack.clock.now + 60,
        metadata: {"cursor" => "\xFFbad".b}
      )

      expect(store.finish(record, outcome, process_id: worker_id, claim_id: record.claim_id)).to be(true)
      expect(count(:claimed)).to eq(0)
      expect(count(:scheduled)).to eq(1)
      stored_meta = JSON.parse(DB[tables[:records]].where(id: record.id).first[:metadata])
      expect(stored_meta["cursor"]).to include("bad")
    end

    it "bounds prune_recurring_runs by run_at cutoff, cleans up NULL job_id markers, and skips unique duplicates" do
      ephemeral_job = Class.new(Mankai::Jobs::Job) do
        config.preserve_finished = false
        config.unique = {}
        def call(**) = Success()
      end
      s = build_stack({"jobs.ephemeral" => ephemeral_job.new})
      run_at = s.clock.now
      envelope = s.builder.call("jobs.ephemeral", {k: 1}).value!

      expect(s.store.push_recurring(envelope, task_key: "hourly", run_at: run_at)).to be(true)
      # Deduplicated by unique: returns false and does not insert a NULL job_id marker.
      duplicate_env = s.builder.call("jobs.ephemeral", {k: 1}).value!
      expect(s.store.push_recurring(duplicate_env, task_key: "other", run_at: run_at + 60)).to be(false)
      expect(DB[tables[:recurring_runs]].where(task_key: "other").count).to eq(0)

      # Job finishes under preserve_finished: false -> record deleted, leaving recurring_runs orphaned.
      work_off(s)
      expect(count(:records)).to eq(0)

      # Also test an explicit NULL job_id marker (e.g., ON DELETE SET NULL or legacy NULL row).
      DB[tables[:recurring_runs]].insert(task_key: "null_marker", run_at: run_at, job_id: nil, created_at: run_at)

      # Pruning older than (run_at - 10) keeps recent markers so a second scheduler cannot duplicate the run.
      s.store.admin.clear_finished(older_than: run_at - 10)
      expect(DB[tables[:recurring_runs]].where(task_key: "hourly").count).to eq(1)
      expect(DB[tables[:recurring_runs]].where(task_key: "null_marker").count).to eq(1)
      expect(s.store.push_recurring(s.builder.call("jobs.ephemeral", {k: 1}).value!,
        task_key: "hourly", run_at: run_at)).to be(false)

      # apply_retention skips pruning when all retentions are nil, and respects the max retention window.
      s.store.admin.apply_retention({"*" => nil})
      expect(DB[tables[:recurring_runs]].where(task_key: "hourly").count).to eq(1)
      s.store.admin.apply_retention({"*" => 60})
      expect(DB[tables[:recurring_runs]].where(task_key: "hourly").count).to eq(1)

      # Pruning older than (run_at + 10) cleans up both orphaned and job_id: NULL rows.
      s.store.admin.clear_finished(older_than: run_at + 10)
      expect(DB[tables[:recurring_runs]].where(task_key: "hourly").count).to eq(0)
      expect(DB[tables[:recurring_runs]].where(task_key: "null_marker").count).to eq(0)
    end

    it "honors declared queue order for ['urgent', '*'] and prefix patterns, preserving global priority with paused queues" do
      enqueuer.call("jobs.echo", {n: 1}, queue: "default", priority: 1)
      enqueuer.call("jobs.echo", {n: 2}, queue: "urgent", priority: 10)
      enqueuer.call("jobs.echo", {n: 3}, queue: "alpha", priority: 5)
      worker_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")

      claimed = store.claim(["urgent", "*"], 3, worker_id)
      expect(claimed.map { |r| [r.queue, r.priority] }).to eq([["urgent", 10], ["default", 1], ["alpha", 5]])

      enqueuer.call("jobs.echo", {n: 4}, queue: "a_low", priority: 10)
      enqueuer.call("jobs.echo", {n: 5}, queue: "z_high", priority: 1)
      enqueuer.call("jobs.echo", {n: 6}, queue: "paused_q", priority: 0)
      store.admin.pause("paused_q")

      global = store.claim(["*"], 3, worker_id)
      expect(global.map { |r| [r.queue, r.priority] }).to eq([["z_high", 1], ["a_low", 10]])

      enqueuer.call("jobs.echo", {n: 7}, queue: "mail_urgent", priority: 20)
      enqueuer.call("jobs.echo", {n: 8}, queue: "mail_a", priority: 10)
      enqueuer.call("jobs.echo", {n: 9}, queue: "mail_z", priority: 1)
      enqueuer.call("jobs.echo", {n: 10}, queue: "mail_paused", priority: 0)
      enqueuer.call("jobs.echo", {n: 11}, queue: "other", priority: 0)
      store.admin.pause("mail_paused")

      prefixed = store.claim(["mail_urgent", "mail*", "*"], 5, worker_id)
      expect(prefixed.map { |r| [r.queue, r.priority] }).to eq(
        [["mail_urgent", 20], ["mail_z", 1], ["mail_a", 10], ["other", 0]]
      )
    end

    it "locks rows inside transactions via skip_locked for clear_queue, retry_failed, and discard_failed" do
      lock_calls = []
      allow(store.database).to receive(:skip_locked).and_wrap_original do |orig, ds|
        lock_calls << [ds.first_source_table, DB.in_transaction?]
        orig.call(ds)
      end

      enqueuer.call("jobs.echo", {n: 1}, queue: "work")
      enqueuer.call("jobs.echo", {n: 2}, queue: "work")
      enqueuer.call("jobs.echo", {n: 3}, queue: "work")
      worker_id = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
      claimed_a, claimed_b = store.claim(["work"], 2, worker_id)

      lock_calls.clear
      expect(store.admin.clear_queue("work")).to eq(1)
      expect(lock_calls).to include([tables[:ready], true])
      expect(count(:ready)).to eq(0)
      expect(count(:claimed)).to eq(2)
      expect(DB[tables[:records]].where(id: [claimed_a.id, claimed_b.id]).count).to eq(2)

      error = Mankai::Jobs::ErrorInfo.from_exception(RuntimeError.new("boom"))
      store.finish(claimed_a, Mankai::Jobs::Outcome.failed(claimed_a.to_envelope, error),
        process_id: worker_id, claim_id: claimed_a.claim_id)
      store.finish(claimed_b, Mankai::Jobs::Outcome.failed(claimed_b.to_envelope, error),
        process_id: worker_id, claim_id: claimed_b.claim_id)

      lock_calls.clear
      expect(store.admin.retry_failed([claimed_a.id])).to eq(1)
      expect(lock_calls).to eq([[tables[:failed], true]])
      expect(store.admin.retry_failed([claimed_a.id])).to eq(0)
      expect(store.admin.discard_failed([claimed_a.id])).to eq(0)

      lock_calls.clear
      expect(store.admin.discard_failed([claimed_b.id])).to eq(1)
      expect(lock_calls).to eq([[tables[:failed], true]])
      expect(DB[tables[:records]].where(id: claimed_b.id).count).to eq(0)
      expect(count(:ready)).to eq(1)
    end
  end
end
