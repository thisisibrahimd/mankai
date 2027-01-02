# frozen_string_literal: true

require_relative "spec_helper"

RSpec.describe "Layer 2: Seeded Stateful Model-Based Testing" do
  let(:inputs) { Mankai::Hardening::AdversarialInputs }
  let(:steps) { inputs.steps(80) }

  describe "Mankai::Cache::Stores::Memory model" do
    it "matches a reference LRU/TTL model across random writes, reads, deletes, cleanups, and oversized payloads" do
      rng = inputs.prng(1001)
      max_bytes = 600
      store = Mankai::Cache::Stores::Memory.new(size: max_bytes)
      now = 1_700_000_000.0
      keys = %w[alpha beta gamma delta epsilon zeta]

      # Reference model mirrors Memory's LRU hash order, byte accounting, and expiry storage.
      model = {} # key => [data, expires_at]
      entry_cost = ->(k, v) { k.bytesize + v.bytesize + Mankai::Cache::Stores::Memory::ENTRY_OVERHEAD }
      model_bytes = -> { model.sum { |k, (v, _)| entry_cost.call(k, v) } }

      steps.times do |step|
        key = keys[rng.rand(keys.length)]
        case rng.rand(7)
        when 0, 1 # normal write
          data = inputs.random_ascii(rng, 4..40).b
          expires_at = rng.rand(3).zero? ? nil : now + rng.rand(1..20)
          written = store.write(key, data, expires_at: expires_at)
          expect(written).to be(true), "step #{step}: expected normal write to succeed"

          model.delete(key)
          model[key] = [data, expires_at]
          if model_bytes.call > max_bytes
            target = max_bytes * 3 / 4
            while model_bytes.call > target && (model.size > 1 || model_bytes.call > max_bytes)
              model.delete(model.first.first)
            end
          end
        when 2 # oversized write: must remove key if present, return false, never evict other live keys
          oversized = ("z" * (max_bytes + 10)).b
          expect(store.write(key, oversized, expires_at: nil)).to be(false), "step #{step}"
          model.delete(key)
        when 3 # read (refreshes LRU position)
          actual = store.read(key)
          expected =
            if model.key?(key)
              entry = model.delete(key)
              model[key] = entry
              entry.first
            end
          expect(actual).to eq(expected), "step #{step}: read(#{key}) mismatch"
        when 4 # delete
          expect(store.delete(key)).to eq(!model.delete(key).nil?), "step #{step}: delete(#{key}) mismatch"
        when 5 # clock advance + cleanup
          now += rng.rand(1..15)
          actual_deleted = store.cleanup(now)
          expired = model.select { |_, (_, exp)| exp && exp <= now }.keys
          expired.each { |k| model.delete(k) }
          expect(actual_deleted).to eq(expired.size), "step #{step}: cleanup count mismatch"
        when 6 # occasional clear
          if rng.rand(5).zero?
            store.clear
            model.clear
          end
        end

        expect(store.count).to eq(model.size), "step #{step}: count mismatch"
        expect(store.bytes).to eq(model_bytes.call), "step #{step}: bytes mismatch"
        expect(store.bytes).to be <= max_bytes, "step #{step}: exceeded max_bytes"
      end
    end
  end

  describe "Mankai::Jobs::Unique::Locks model" do
    it "matches a reference lock/expiry model without stale expiry entries deleting active locks" do
      rng = inputs.prng(1002)
      now = Time.utc(2027, 1, 2, 12, 0, 0)
      locks = Mankai::Jobs::Unique::Locks.new(clock: -> { now })
      key_pool = %w[k1 k2 k3 k4]
      next_id = 0

      # Reference model: key => { id:, expires_at: (nil while active; Time when succeeded with period) }
      model = {}
      envelopes_by_id = {}

      drop_model_expired = lambda do
        model.delete_if { |_, info| info[:expires_at] && info[:expires_at] <= now }
      end

      steps.times do |step|
        case rng.rand(6)
        when 0, 1 # acquire
          key = key_pool[rng.rand(key_pool.length)]
          period = rng.rand(2).zero? ? nil : 10
          next_id += 1
          env = Mankai::Jobs::Envelope.new(
            id: "job_#{next_id}",
            job: "jobs.test",
            args: {},
            queue: "default",
            priority: 0,
            scheduled_at: nil,
            attempts: 0,
            enqueued_at: now,
            concurrency: nil,
            unique: Mankai::Jobs::Unique::Lock.new(key: key, period: period)
          )
          drop_model_expired.call
          result = locks.acquire(env)
          if model.key?(key)
            expect(result).to be_a(Mankai::Jobs::Unique::Duplicate), "step #{step}: expected Duplicate for #{key}"
            expect(result.existing_id).to eq(model[key][:id]), "step #{step}: existing_id mismatch"
          else
            expect(result).to be_nil, "step #{step}: expected acquire to succeed for #{key}"
            model[key] = {id: env.id, expires_at: nil}
            envelopes_by_id[env.id] = env
          end
        when 2 # re-acquire by current holder (retry semantics)
          active_ids = model.values.map { |v| v[:id] }
          next if active_ids.empty?

          env = envelopes_by_id[active_ids[rng.rand(active_ids.length)]]
          drop_model_expired.call
          if model[env.unique.key]&.dig(:id) == env.id
            expect(locks.acquire(env)).to be_nil, "step #{step}: holder retry acquire should succeed"
          end
        when 3 # release or finish with random status
          next if envelopes_by_id.empty?

          env = envelopes_by_id.values[rng.rand(envelopes_by_id.size)]
          status = %i[succeeded failed discarded][rng.rand(3)]
          locks.release(env, status)

          if model[env.unique.key]&.dig(:id) == env.id
            if env.unique.released_by?(status)
              model.delete(env.unique.key)
            else
              model[env.unique.key][:expires_at] = env.unique.expires_at(env.enqueued_at)
            end
          end
        when 4 # advance clock
          now += rng.rand(1..15)
        when 5 # occasional clear
          if rng.rand(6).zero?
            locks.clear
            model.clear
          end
        end

        drop_model_expired.call
        expect(locks.size).to eq(model.size), "step #{step}: lock size mismatch"
      end
    end
  end

  describe "Mankai::Jobs::SQL::Store + Admin state-machine invariants", :sql do
    it "preserves single-table state, semaphore bounds, and claim/admin isolation across random operations" do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "jobs_model") do |sandbox|
        rng = inputs.prng(1003)
        now = Time.utc(2027, 1, 2, 12, 0, 0)
        store = Mankai::Jobs::SQL::Store.new(db: sandbox.db, clock: -> { now })
        process_id = store.processes.register(
          kind: "worker", name: "hardening-worker", pid: Process.pid, hostname: "hardening-host"
        )

        queues = %w[urgent mail_a mail_b default]
        concurrency_keys = %w[acct:1 acct:2]
        claimed_records = []
        next_seq = 0
        sql_steps = [steps, 60].min

        assert_invariants = lambda do |step|
          # 1. Every job appears in at most one execution table, and finished jobs appear in zero.
          exec_tables = %i[ready scheduled claimed blocked failed]
          seen_job_ids = Hash.new { |h, k| h[k] = [] }
          exec_tables.each do |name|
            sandbox.db[store.tables[name]].select_map(:job_id).each do |jid|
              seen_job_ids[jid] << name
            end
          end

          seen_job_ids.each do |jid, locations|
            expect(locations.size).to eq(1),
              "step #{step}: job #{jid} present in multiple execution tables: #{locations.inspect}"
          end

          finished_ids = sandbox.db[store.tables[:records]].exclude(finished_at: nil).select_map(:id)
          finished_in_exec = finished_ids.select { |jid| seen_job_ids.key?(jid) }
          expect(finished_in_exec).to be_empty,
            "step #{step}: finished jobs still in execution tables: #{finished_in_exec.inspect}"

          # 2. Semaphore values stay within [0, limit] (limit is 1 or 2 in this model).
          sandbox.db[store.tables[:semaphores]].all.each do |sem|
            expect(sem[:value]).to be >= 0, "step #{step}: negative semaphore #{sem.inspect}"
            expect(sem[:value]).to be <= 2, "step #{step}: semaphore exceeded limit #{sem.inspect}"
          end

          # 3. No paused queue should ever be claimed when claiming while paused (checked inline on claim).
        end

        sql_steps.times do |step|
          case rng.rand(10)
          when 0, 1, 2 # enqueue (ready, scheduled, concurrency-limited, or unique)
            next_seq += 1
            queue = queues[rng.rand(queues.length)]
            scheduled_at = rng.rand(3).zero? ? now + rng.rand(5..30) : nil
            concurrency =
              if rng.rand(2).zero?
                Mankai::Jobs::Concurrency::Lock.new(
                  key: concurrency_keys[rng.rand(concurrency_keys.length)],
                  limit: 2,
                  duration: 60,
                  on_conflict: :block
                )
              end
            unique =
              if rng.rand(3).zero?
                Mankai::Jobs::Unique::Lock.new(key: "u_#{rng.rand(3)}", period: nil)
              end
            env = Mankai::Jobs::Envelope.new(
              id: format("job_%04d", next_seq),
              job: "jobs.model",
              args: {"seq" => next_seq},
              queue: queue,
              priority: rng.rand(-5..5),
              scheduled_at: scheduled_at,
              attempts: 0,
              enqueued_at: now,
              concurrency: concurrency,
              unique: unique
            )
            store.push_many([env])
          when 3, 4 # claim with varied queue patterns
            patterns = [["urgent", "*"], ["mail*", "*"], ["*"]][rng.rand(3)]
            paused = store.paused_queues
            batch = store.claim(patterns, rng.rand(1..3), process_id)
            batch.each do |rec|
              expect(paused).not_to include(rec.queue), "step #{step}: claimed from paused queue #{rec.queue}"
            end
            claimed_records.concat(batch)
          when 5, 6 # finish a claimed job (succeeded, failed, or retry)
            next if claimed_records.empty?

            rec = claimed_records.delete_at(rng.rand(claimed_records.length))
            env = rec.to_envelope
            outcome =
              case rng.rand(3)
              when 0 then Mankai::Jobs::Outcome.succeeded(env)
              when 1 then Mankai::Jobs::Outcome.failed(env, Mankai::Jobs::ErrorInfo.from_exception(RuntimeError.new("boom")))
              else Mankai::Jobs::Outcome.retry(env, Mankai::Jobs::ErrorInfo.from_exception(RuntimeError.new("retry")),
                at: now + 10)
              end
            store.finish(rec, outcome)
          when 7 # pause or resume a queue
            queue = queues[rng.rand(queues.length)]
            if store.paused_queues.include?(queue)
              store.admin.resume(queue)
            else
              store.admin.pause(queue)
            end
          when 8 # dispatch scheduled + concurrency maintenance + clock advance
            now += rng.rand(5..25)
            store.dispatch_scheduled
            store.concurrency_maintenance
          when 9 # admin retry_failed / discard_failed / clear_queue (must NEVER delete claimed jobs!)
            case rng.rand(3)
            when 0
              failed_ids = store.admin.failed_jobs(limit: 5).map { |row| row[:id] }
              store.admin.retry_failed(failed_ids) unless failed_ids.empty?
            when 1
              failed_ids = store.admin.failed_jobs(limit: 5).map { |row| row[:id] }
              store.admin.discard_failed(failed_ids) unless failed_ids.empty?
            when 2
              claimed_ids_before = sandbox.db[store.tables[:claimed]].select_map(:job_id).sort
              store.admin.clear_queue(queues[rng.rand(queues.length)])
              claimed_ids_after = sandbox.db[store.tables[:claimed]].select_map(:job_id).sort
              expect(claimed_ids_after).to eq(claimed_ids_before),
                "step #{step}: clear_queue modified claimed jobs!"
            end
          end

          assert_invariants.call(step)
        end
      end
    end
  end

  describe "Mankai::Sockets::Hub model" do
    it "matches a reference subscription set across add, remove, receive, and injected backend failures" do
      rng = inputs.prng(1004)
      failing_streams = Set.new

      backend = Class.new do
        attr_reader :subscribed

        def initialize(failing_streams)
          @failing_streams = failing_streams
          @subscribed = {}
        end

        def subscribe(stream, listener)
          raise "backend subscribe failure for #{stream}" if @failing_streams.include?(stream)

          @subscribed[stream] = listener
        end

        def unsubscribe(stream, _listener)
          @subscribed.delete(stream)
        end

        def emit(stream, payload, id:)
          listener = @subscribed[stream]
          listener&.call(Mankai::Sockets::Broadcast.new(id: id, stream: stream, payload: payload))
        end
      end.new(failing_streams)

      session_class = Class.new do
        attr_reader :id, :received
        attr_accessor :raise_on_receive

        def initialize(id)
          @id = id
          @received = []
          @raise_on_receive = false
        end

        def broadcast_received(broadcast)
          raise "session #{@id} blew up" if @raise_on_receive

          @received << broadcast.payload
        end
      end

      sessions = Array.new(4) { |i| session_class.new(i) }
      hub = Mankai::Sockets::Hub.new(backend: backend, sessions: Mankai::Sockets::Sessions.new)
      stream_names = %w[chat:1 chat:2 chat:3 chat:4]
      streams = stream_names.map { |n| Mankai::Sockets::Stream.new(name: n) }

      # Reference model: session => Set<String>
      model = sessions.to_h { |s| [s, Set.new] }

      steps.times do |step|
        session = sessions[rng.rand(sessions.length)]
        case rng.rand(5)
        when 0, 1 # add 1..3 streams (some possibly failing on backend subscribe)
          chosen = streams.sample(rng.rand(1..3), random: rng)
          failing_streams.clear
          failing_streams << chosen.last.name if rng.rand(4).zero?

          before_streams = model[session].dup
          begin
            hub.add(session, chosen)
            chosen.each { |st| model[session] << st.name }
          rescue RuntimeError
            # Failed add MUST roll back only newly added streams and preserve pre-existing streams.
            expect(model[session]).to eq(before_streams)
          ensure
            failing_streams.clear
          end
        when 2 # remove subset or all streams
          if rng.rand(2).zero?
            names = stream_names.sample(rng.rand(1..2), random: rng)
            hub.remove(session, names)
            names.each { |n| model[session].delete(n) }
          else
            hub.remove(session)
            model[session].clear
          end
        when 3, 4 # emit broadcast; a raising session must NOT prevent sibling sessions from receiving
          stream = stream_names[rng.rand(stream_names.length)]
          payload = "msg_#{step}"
          broken = sessions[rng.rand(sessions.length)]
          broken.raise_on_receive = true

          before_counts = sessions.to_h { |s| [s, s.received.size] }
          backend.emit(stream, payload, id: step)
          broken.raise_on_receive = false

          sessions.each do |s|
            should_receive = model[s].include?(stream) && !s.equal?(broken)
            expected_count = before_counts[s] + (should_receive ? 1 : 0)
            expect(s.received.size).to eq(expected_count),
              "step #{step}: delivery mismatch for session #{s.id} on #{stream}"
          end
        end

        # Backend subscription set must always equal the exact union of model streams!
        expected_backend = model.values.reduce(Set.new, :|)
        expect(backend.subscribed.keys.to_set).to eq(expected_backend),
          "step #{step}: backend subscribed streams diverged from model"
      end
    end
  end
end
