# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "spec_helper"

RSpec.describe "Layers 3 & 4: Concurrency, Lock-Free IO, Trap Safety, Faults, Leaks & SQL TOCTOU" do
  let(:probes) { Mankai::Hardening::Probes }

  describe "Lock-free IO and callback boundaries" do
    it "never holds Jobs::Reloader@mutex during app.reload and resets @reloading on error" do
      Dir.mktmpdir("mankai_reloader_hardening") do |dir|
        FileUtils.mkdir_p(File.join(dir, "app"))
        target = File.join(dir, "app", "sample.rb")
        File.write(target, "v1")

        app = Class.new do
          attr_accessor :reloader, :should_raise, :reloads

          def initialize
            @should_raise = false
            @reloads = 0
          end

          def reload
            Mankai::Hardening::Probes.assert_unlocked(
              reloader.instance_variable_get(:@mutex),
              label: "Reloader@mutex"
            )
            @reloads += 1
            raise "simulated reload failure" if @should_raise
          end
        end.new

        reloader = Mankai::Jobs::Reloader.new(app: app, root: dir)
        app.reloader = reloader

        # Trigger a real change and make reload fail; @reloading must reset cleanly.
        File.write(target, "v2_longer")
        app.should_raise = true
        expect { reloader.call }.to raise_error(RuntimeError, /simulated reload failure/)
        expect(reloader.instance_variable_get(:@reloading)).to be(false)

        # Subsequent call succeeds cleanly without deadlocking.
        app.should_raise = false
        expect(reloader.call).to be(true)
        expect(app.reloads).to eq(2)
      end
    end

    it "never holds Sockets::Hub@mutex during backend subscribe/unsubscribe or session delivery" do
      backend = Class.new do
        attr_accessor :hub

        def subscribe(_stream, _listener)
          Mankai::Hardening::Probes.assert_unlocked(hub.instance_variable_get(:@mutex), label: "Hub@mutex (subscribe)")
        end

        def unsubscribe(_stream, _listener)
          Mankai::Hardening::Probes.assert_unlocked(hub.instance_variable_get(:@mutex),
            label: "Hub@mutex (unsubscribe)")
        end
      end.new

      session = Class.new do
        attr_accessor :hub
        attr_reader :delivered

        def initialize
          @delivered = 0
        end

        def broadcast_received(_broadcast)
          Mankai::Hardening::Probes.assert_unlocked(hub.instance_variable_get(:@mutex), label: "Hub@mutex (deliver)")
          @delivered += 1
        end
      end.new

      hub = Mankai::Sockets::Hub.new(backend: backend, sessions: Mankai::Sockets::Sessions.new)
      backend.hub = hub
      session.hub = hub

      stream = Mankai::Sockets::Stream.new(name: "room:1")
      hub.add(session, [stream])
      hub.send(:receive, Mankai::Sockets::Broadcast.new(id: 1, stream: "room:1", payload: "{}"))
      hub.remove(session)

      expect(session.delivered).to eq(1)
    end

    it "never holds Jobs::SQL::Backend@process_store_mutex during builder and disconnects losing pools on race", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "backend_race") do |sandbox|
        app_store = Mankai::Jobs::SQL::Store.new(db: sandbox.db)
        entered = Queue.new
        release = Queue.new
        disconnected = Queue.new

        backend = nil
        builder = lambda do
          probes.assert_unlocked(
            backend.instance_variable_get(:@process_store_mutex),
            label: "Backend@process_store_mutex"
          )
          fake_db = Class.new do
            def initialize(disconnected)
              @disconnected = disconnected
            end

            def disconnect
              @disconnected << object_id
            end
          end.new(disconnected)

          fake_store = Data.define(:db).new(db: fake_db)
          entered << true
          release.pop(timeout: 5)
          fake_store
        end

        backend = Mankai::Jobs::SQL::Backend.new(
          store: app_store,
          runner: Object.new,
          builder: Object.new,
          logger: nil,
          process_store_builder: builder
        )

        probes.assert_no_leaked_threads do
          t1 = Thread.new { backend.process_store }
          t2 = Thread.new { backend.process_store }
          begin
            2.times { expect(entered.pop(timeout: 5)).to be(true) }
            2.times { release << true }

            s1 = t1.value
            s2 = t2.value
            expect(s1).to equal(s2)
            expect(disconnected.size).to eq(1)
          ensure
            2.times { release << true }
            t1.join(2)
            t2.join(2)
          end
        end
      end
    end

    it "serializes concurrent Cache::SQL::Store#close callers and spawns no expiry thread after close", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :cache, tag: "cache_close") do |sandbox|
        in_expiry = Queue.new
        allow_finish = Queue.new
        expiry_calls = 0

        store = Mankai::Cache::SQL::Store.new(
          db: sandbox.db,
          expiry: :thread,
          expiry_batch_size: 2
        )

        allow(store.instance_variable_get(:@expiry)).to receive(:call) do
          expiry_calls += 1
          in_expiry << true
          allow_finish.pop(timeout: 5)
        end

        probes.assert_no_leaked_threads do
          store.write("k1", "v1".b, expires_at: nil)
          expect(in_expiry.pop(timeout: 5)).to be(true)

          closers_entered = Queue.new
          closed_order = Queue.new
          t1 = Thread.new do
            closers_entered << :t1
            store.close
            closed_order << :t1
          end
          t2 = Thread.new do
            closers_entered << :t2
            store.close
            closed_order << :t2
          end

          begin
            2.times { expect(closers_entered.pop(timeout: 5)).not_to be_nil }
            deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
            until (t1.status == "sleep" && t2.status == "sleep") ||
                  Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
              Thread.pass
            end

            # Both close calls must be blocked waiting while expiry is still active.
            expect(t1.alive?).to be(true)
            expect(t2.alive?).to be(true)
            expect(closed_order.empty?).to be(true)

            allow_finish << true
            expect(t1.join(2)).to eq(t1)
            expect(t2.join(2)).to eq(t2)
            expect(closed_order.size).to eq(2)

            # Post-close writes must NOT spawn another background expiry thread.
            store.write("k2", "v2".b, expires_at: nil)
            store.write("k3", "v3".b, expires_at: nil)
            expect(expiry_calls).to eq(1)
          ensure
            allow_finish << true
            t1.join(2)
            t2.join(2)
            store.close
          end
        end
      end
    end
  end

  describe "OS signal trap-context safety" do
    it "allows Runtime::Sleeper#wake_up from a real SIGUSR1 trap handler without ThreadError" do
      probes.assert_no_leaked_ios do
        sleeper = Mankai::Jobs::Runtime::Sleeper.new
        begin
          expect { probes.assert_trap_safe { sleeper.wake_up } }.not_to raise_error
        ensure
          sleeper.close
        end
      end
    end

    it "allows Jobs::SQL::Processes::Base#stop from a real SIGUSR1 trap handler", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "trap_base") do |sandbox|
        store = Mankai::Jobs::SQL::Store.new(db: sandbox.db)
        process = Mankai::Jobs::SQL::Processes::Base.new(store: store, logger: nil)
        begin
          expect(process.stopped?).to be(false)
          probes.assert_trap_safe { process.stop }
          expect(process.stopped?).to be(true)
        ensure
          process.send(:close_pipes)
        end
      end
    end

    it "allows Jobs::SQL::Supervisor#enqueue_signal from a real SIGUSR1 trap handler", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "trap_sup") do |sandbox|
        store = Mankai::Jobs::SQL::Store.new(db: sandbox.db)
        spec = Mankai::Jobs::SQL::Supervisor::Spec.new(kind: :worker, options: {})
        supervisor = Mankai::Jobs::SQL::Supervisor.new(
          store: store,
          logger: nil,
          specs: [spec],
          build: ->(_) {},
          mode: :async
        )
        reader, writer = IO.pipe
        supervisor.instance_variable_set(:@signal_reader, reader)
        supervisor.instance_variable_set(:@signal_writer, writer)

        begin
          probes.assert_trap_safe { supervisor.send(:enqueue_signal, "T") }
          expect(reader.read_nonblock(1)).to eq("T")
        ensure
          reader.close unless reader.closed?
          writer.close unless writer.closed?
          supervisor.send(:close_pipes)
        end
      end
    end
  end

  describe "Fault injection & error isolation" do
    it "keeps ThreadPool healthy when callbacks raise, restores capacity on closed queue, and leaks no threads" do
      probes.assert_no_leaked_threads do
        errors_seen = Queue.new
        done = Queue.new
        pool = Mankai::Jobs::Runtime::ThreadPool.new(
          1,
          on_error: lambda { |err|
            errors_seen << err
            raise "on_error callback exploded"
          },
          on_idle: -> { raise "on_idle callback exploded" }
        )

        begin
          expect { pool.post }.to raise_error(ArgumentError, /block is required/)
          expect(pool.available_capacity).to eq(1)

          # Job raises + on_error raises + on_idle raises -> worker thread must survive and run next job.
          pool.post { raise "job failed" }
          expect(errors_seen.pop(timeout: 5).message).to eq("job failed")

          # Wait for pool to become idle before posting the next job.
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
          Thread.pass until pool.available_capacity == 1 || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          expect(pool.available_capacity).to eq(1)

          pool.post { done << :survived }
          expect(done.pop(timeout: 5)).to eq(:survived)
        ensure
          pool.shutdown
          expect(pool.wait_for_termination(2)).to be(true)
        end

        # Posting after shutdown raises ClosedQueueError and must NOT leak @available.
        expect { pool.post { nil } }.to raise_error(ClosedQueueError)
        expect(pool.available_capacity).to eq(1)
      end
    end

    it "delivers RunMonitor error_reporter and on_hung even when :hung notification subscriber raises" do
      now = 100.0
      reported_errors = []
      hung_envelopes = []

      broken_instrumenter = Class.new do
        def instrument(_event, **_payload)
          raise "notifications subscriber exploded"
        end
      end.new

      reporter = ->(error, **context) { reported_errors << [error, context] }

      monitor = Mankai::Jobs::Runtime::RunMonitor.new(
        instrumenter: broken_instrumenter,
        error_reporter: reporter,
        hung_after: 10,
        hung_grace: 5,
        on_hung: ->(envelopes) { hung_envelopes.concat(envelopes) },
        clock: -> { now }
      )

      env = Mankai::Jobs::Envelope.new(
        id: "job_hung_1", job: "jobs.slow", args: {}, queue: "default", priority: 0,
        scheduled_at: nil, attempts: 1, enqueued_at: Time.utc(2027, 1, 2), concurrency: nil
      )

      started = Queue.new
      finish = Queue.new
      probes.assert_no_leaked_threads do
        worker = Thread.new do
          monitor.watch(env, nil) do
            started << true
            finish.pop(timeout: 5)
          end
        end

        begin
          expect(started.pop(timeout: 5)).to be(true)
          now = 120.0
          monitor.check

          expect(reported_errors.size).to eq(1)
          expect(reported_errors.first.first).to be_a(Mankai::Jobs::JobHungError)
          expect(hung_envelopes.map(&:id)).to eq(["job_hung_1"])
        ensure
          finish << true
          worker.join(2)
        end
      end
    end

    it "isolates Wakeup::Listener from raising callbacks, stops promptly during backoff, and leaks nothing" do
      probes.assert_no_leaked_threads do
        probes.assert_no_leaked_ios do
          attempts = Queue.new
          events = Class.new do
            def event(_name, **_payload)
              raise "events callback exploded"
            end
          end.new

          listener_class = Class.new(Mankai::Jobs::SQL::Wakeup::Listener) do
            const_set(:MECHANISM, :hardening_test)

            def initialize(attempts:, **)
              super(**)
              @attempts = attempts
              @count = 0
            end

            def listen(_db, ready)
              @count += 1
              @attempts << @count
              if @count == 1
                ready.call
                safely { receive(["default"]) }
                raise "transient connection drop"
              end
              ready.call
              # Block until stopped via pause sleeper.
              pause_sleeper&.sleep(30)
            end
          end

          fake_db = Class.new do
            def disconnect; end
          end.new

          listener = listener_class.new(
            attempts: attempts,
            connect: -> { fake_db },
            process_id: 1,
            events: events,
            min_backoff: 0.01,
            stop_timeout: 2
          )

          delivered = Queue.new
          begin
            listener.start(lambda { |queues|
              delivered << queues
              raise "receiver exploded"
            })

            expect(delivered.pop(timeout: 5)).to eq(["default"])
            expect(delivered.pop(timeout: 5)).to eq([])
            # Listener must survive raising receiver & events and reconnect on attempt 2.
            expect(attempts.pop(timeout: 5)).to eq(1)
            expect(attempts.pop(timeout: 5)).to eq(2)

            # Stopping while sleeping in listen returns promptly and closes all pipes/threads.
            started_stop = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            listener.stop
            elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_stop
            expect(elapsed).to be < 1.5
            expect(listener.healthy?).to be(false)

            # Late listening/lost callbacks after stop must never flip healthy? back to true.
            listener.send(:listening)
            expect(listener.healthy?).to be(false)
          ensure
            listener.stop
          end
        end
      end
    end
  end

  describe "Deterministic SQL TOCTOU protection", :sql do
    it "Semaphores#delete_expired skips a row concurrently refreshed between SELECT and DELETE" do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "sem_toctou") do |sandbox|
        now = Time.utc(2027, 1, 2, 12, 0, 0)
        sem_table = Mankai::Jobs::SQL::Tables.new[:semaphores]

        # Insert an initially expired row.
        row_id = sandbox.db[sem_table].insert(
          key: "acct:race",
          value: 0,
          expires_at: now - 10,
          created_at: now - 60,
          updated_at: now - 60
        )

        # Unfrozen delegator intercepts `all` (the SELECT phase) and refreshes expires_at before DELETE runs.
        refreshed = false
        db_proxy = Class.new do
          def initialize(real_db, sem_table, row_id, future_time, &on_select)
            @real_db = real_db
            @sem_table = sem_table
            @row_id = row_id
            @future_time = future_time
            @on_select = on_select
          end

          def [](table)
            ds = @real_db[table]
            return ds unless table == @sem_table

            wrap(ds)
          end

          private

          def wrap(ds)
            on_select = @on_select
            real_db = @real_db
            sem_table = @sem_table
            row_id = @row_id
            future_time = @future_time
            wrapper_class = Class.new do
              define_method(:initialize) { |inner| @inner = inner }
              define_method(:all) do |*args, **kwargs, &blk|
                rows = @inner.all(*args, **kwargs, &blk)
                if on_select.call(rows)
                  real_db[sem_table].where(id: row_id).update(expires_at: future_time)
                end
                rows
              end
              define_method(:method_missing) do |name, *args, **kwargs, &blk|
                res = @inner.public_send(name, *args, **kwargs, &blk)
                res.is_a?(Sequel::Dataset) ? wrapper_class.new(res) : res
              end
              define_method(:respond_to_missing?) { |name, include_private = false|
                @inner.respond_to?(name, include_private)
              }
            end
            wrapper_class.new(ds)
          end
        end.new(sandbox.db, sem_table, row_id, now + 300) do |rows|
          if !refreshed && rows.any? { |r| r[:id] == row_id }
            refreshed = true
            true
          else
            false
          end
        end

        semaphores = Mankai::Jobs::SQL::Semaphores.new(db: db_proxy, table: sem_table, clock: -> { now })
        deleted = semaphores.delete_expired

        expect(refreshed).to be(true)
        expect(deleted).to eq(0)
        expect(sandbox.db[sem_table].where(id: row_id).count).to eq(1)
      end
    end

    it "Admin#retry_failed, discard_failed, and clear_queue lock rows with skip_locked inside a transaction" do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "admin_tx") do |sandbox|
        now = Time.utc(2027, 1, 2, 12, 0, 0)
        store = Mankai::Jobs::SQL::Store.new(db: sandbox.db, clock: -> { now })
        process_id = store.processes.register(
          kind: "worker", name: "admin-worker", pid: Process.pid, hostname: "hardening-host"
        )

        # Create 2 failed jobs and 1 ready job.
        2.times do |i|
          env = Mankai::Jobs::Envelope.new(
            id: "job_fail_#{i}", job: "jobs.test", args: {}, queue: "default", priority: 0,
            scheduled_at: nil, attempts: 0, enqueued_at: now, concurrency: nil
          )
          store.push_many([env])
          rec = store.claim(["default"], 1, process_id).first
          store.finish(rec, Mankai::Jobs::Outcome.failed(rec.to_envelope, Mankai::Jobs::ErrorInfo.from_exception(RuntimeError.new("err"))))
        end

        store.push_many([
          Mankai::Jobs::Envelope.new(
            id: "job_ready_1", job: "jobs.test", args: {}, queue: "cleanup_q", priority: 0,
            scheduled_at: nil, attempts: 0, enqueued_at: now, concurrency: nil
          )
        ])

        skip_locked_in_tx = []
        allow(store.database).to receive(:skip_locked).and_wrap_original do |orig, ds|
          skip_locked_in_tx << sandbox.db.in_transaction?
          orig.call(ds)
        end

        failed = store.admin.failed_jobs
        expect(store.admin.retry_failed([failed[0][:id]])).to eq(1)
        expect(store.admin.discard_failed([failed[1][:id]])).to eq(1)
        expect(store.admin.clear_queue("cleanup_q")).to eq(1)

        expect(skip_locked_in_tx).not_to be_empty
        expect(skip_locked_in_tx).to all(be(true))
      end
    end
  end
end
