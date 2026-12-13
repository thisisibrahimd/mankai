# frozen_string_literal: true

require "dry/monitor"

RSpec.describe "SQL job controls: unique, snooze, output, preserve, retention, transactional" do
  def job(&block)
    Class.new(Mankai::Jobs::Job, &block)
  end

  def ok_job(**settings)
    job do
      settings.each { |name, value| config.public_send(:"#{name}=", value) }
      define_method(:call) { |**| Success() }
    end
  end

  def record_for(id)
    DB[tables[:records]].where(uuid: id).first
  end

  describe "unique jobs" do
    it "rejects a duplicate while the first is waiting, and accepts it once that finished" do
      stack = build_stack({"jobs.x" => ok_job(unique: {by: :user_id}).new})

      first = stack.enqueuer.call("jobs.x", {user_id: 1}).value!
      expect(stack.enqueuer.call("jobs.x", {user_id: 1})).to eq(Dry::Monads::Failure[:duplicate, first.id])
      expect(stack.enqueuer.call("jobs.x", {user_id: 2})).to be_success
      expect(count(:records)).to eq(2)

      work_off(stack)
      expect(record_for(first.id)[:unique_key]).to be_nil
      expect(stack.enqueuer.call("jobs.x", {user_id: 1})).to be_success
    end

    it "keeps the key through retries and a scheduled wait, and frees it on failure" do
      failing = job do
        config.unique = {}
        config.max_attempts = 2
        define_method(:call) { |**| Failure(:nope) }
      end
      stack = build_stack({"jobs.x" => failing.new})

      stack.enqueuer.call("jobs.x", {})
      expect(work_off(stack).map(&:status)).to eq([:retry])
      expect(stack.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      stack.clock.advance(3600)
      stack.store.dispatch_scheduled
      expect(work_off(stack).map(&:status)).to eq([:failed])
      expect(stack.enqueuer.call("jobs.x", {})).to be_success
    end

    it "with a period, keeps a succeeded job's key until the period ends" do
      stack = build_stack({"jobs.x" => ok_job(unique: {period: 3600}).new})

      stack.enqueuer.call("jobs.x", {})
      work_off(stack)
      expect(stack.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      stack.clock.advance(3600)
      expect(stack.enqueuer.call("jobs.x", {})).to be_success
    end

    it "with a period, keeps an unpreserved job's row until the period ends, then deletes it" do
      stack = build_stack({"jobs.x" => ok_job(unique: {period: 3600}).new}, preserve_finished: false)

      first = stack.enqueuer.call("jobs.x", {}).value!
      work_off(stack)
      expect(record_for(first.id)).to include(outcome: "succeeded")
      expect(stack.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      expect(stack.store.release_unique_keys).to eq(0)
      stack.clock.advance(3600)
      expect(stack.store.release_unique_keys).to eq(1)
      expect(record_for(first.id)).to be_nil
    end

    it "with a period, keeps blocking duplicates after clear_finished until the period ends" do
      stack = build_stack({"jobs.x" => ok_job(unique: {period: 3600}).new})

      first = stack.enqueuer.call("jobs.x", {}).value!
      work_off(stack)
      stack.clock.advance(60)
      expect(stack.store.admin.clear_finished(older_than: stack.clock.call)).to eq(0)
      expect(stack.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      stack.clock.advance(3600)
      expect(stack.store.admin.clear_finished(older_than: stack.clock.call)).to eq(1)
      expect(record_for(first.id)).to be_nil
    end

    it "frees the key of a job dropped by its concurrency limit" do
      klass = ok_job(unique: {by: :n}, concurrency: {limit: 1, on_conflict: :discard})
      stack = build_stack({"jobs.x" => klass.new})

      stack.enqueuer.call("jobs.x", {n: 1})
      dropped = stack.enqueuer.call("jobs.x", {n: 2}).value!
      expect(record_for(dropped.id)).to include(outcome: "discarded", unique_key: nil)
      expect(stack.enqueuer.call("jobs.x", {n: 2})).to be_success
    end

    it "stores the rest of a batch, reporting duplicates in place" do
      stack = build_stack({"jobs.x" => ok_job(unique: {by: :n}).new})
      existing = stack.enqueuer.call("jobs.x", {n: 1}).value!

      results = stack.enqueuer.call_many([["jobs.x", {n: 1}], ["jobs.x", {n: 2}], ["jobs.x", {n: 2}]]).value!
      expect(results.map(&:class)).to eq([Mankai::Jobs::Unique::Duplicate, Mankai::Jobs::Envelope, Mankai::Jobs::Unique::Duplicate])
      expect(results.first.existing_id).to eq(existing.id)
      expect(results.last.existing_id).to eq(results[1].id)
      expect(count(:records)).to eq(2)
      expect(count(:ready)).to eq(2)
    end

    it "does not abort the caller's open transaction" do
      stack = build_stack({"jobs.x" => ok_job(unique: {}).new})
      stack.enqueuer.call("jobs.x", {})

      DB.transaction do
        expect(stack.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)
        expect(stack.enqueuer.call("jobs.x", {other: true})).to be_success
      end
      expect(count(:records)).to eq(2)
    end

    it "does not deadlock when concurrent batches take the same unique and concurrency keys in different orders" do
      klass = ok_job(unique: {by: [:account_id, :n]}, concurrency: {limit: 1, key: :account_id})
      stack = build_stack({"jobs.x" => klass.new})
      errors = Queue.new
      keys = (1..6).to_a

      Array.new(4) { |index|
        Thread.new do
          order = index.even? ? keys : keys.reverse
          5.times do |round|
            result = stack.enqueuer.call_many(order.map { ["jobs.x", {account_id: _1, n: (round + _1) % 3}] })
            errors << result.failure if result.failure?
          end
        rescue StandardError => exception
          errors << exception
        end
      }.each(&:join)

      expect(errors.size).to eq(0)
      expect(count(:records)).to eq(18) # 6 accounts x 3 values of n
    end

    it "lets a recurring task's duplicate run through without failing the scheduler" do
      stack = build_stack({"jobs.x" => ok_job(unique: {}).new})
      stack.enqueuer.call("jobs.x", {})
      envelope = stack.builder.call("jobs.x", {}).value!

      expect(stack.store.push_recurring(envelope, task_key: "t", run_at: stack.clock.now)).to be(true)
      expect(count(:records)).to eq(1)
    end
  end

  describe "snooze" do
    it "reschedules without using up an attempt" do
      klass = job do
        config.max_attempts = 1
        define_method(:call) { |envelope:| envelope.metadata["snoozes"].to_i < 2 ? snooze(60) : Success() }
      end
      stack = build_stack({"jobs.x" => klass.new})
      id = stack.enqueuer.call("jobs.x", {}).value!.id

      2.times do
        expect(work_off(stack).map { [_1.status, _1.snoozed?] }).to eq([[:retry, true]])
        expect(record_for(id)[:attempts]).to eq(0)
        stack.clock.advance(60)
        stack.store.dispatch_scheduled
      end
      expect(work_off(stack).map(&:status)).to eq([:succeeded])
      expect(JSON.parse(record_for(id)[:metadata])).to eq("snoozes" => 2)
    end
  end

  describe "recorded output" do
    it "is stored with the finished job and returned by #job" do
      klass = job do
        config.record_output = true
        define_method(:call) { |n:| Success({"square" => n * n}) }
      end
      stack = build_stack({"jobs.x" => klass.new, "jobs.plain" => ok_job.new})
      id = stack.enqueuer.call("jobs.x", {n: 3}).value!.id
      plain = stack.enqueuer.call("jobs.plain", {}).value!.id
      expect(stack.backend.job(id)).to include(state: :ready, output: nil)

      work_off(stack)
      expect(stack.backend.job(id)).to include(id: id, state: :succeeded, output: {"square" => 9}, args: {"n" => 3},
        error: nil)
      expect(stack.backend.job(plain)[:output]).to be_nil
      expect(stack.backend.job("missing")).to be_nil
    end

    it "reports state and error for failed jobs" do
      klass = job { define_method(:call) { |**| raise "boom" } }
      stack = build_stack({"jobs.x" => klass.new})
      id = stack.enqueuer.call("jobs.x", {}).value!.id
      work_off(stack)

      expect(stack.backend.job(id)).to include(state: :failed)
      expect(stack.backend.job(id)[:error]).to include("class" => "RuntimeError", "message" => "boom")
    end

    it "drops output too large to store, with an event" do
      klass = job do
        config.record_output = true
        define_method(:call) { |**| Success("x" * 70_000) }
      end
      notifications = Dry::Monitor::Notifications.new(:test)
      notifications.register_event(:"mankai.jobs.sql.output_dropped")
      dropped = []
      notifications.subscribe(:"mankai.jobs.sql.output_dropped") { dropped << _1[:bytes] }
      stack = build_stack({"jobs.x" => klass.new}, instrumenter: Mankai::Jobs::Instrumenter.new(notifications))
      id = stack.enqueuer.call("jobs.x", {}).value!.id

      expect(work_off(stack).map(&:status)).to eq([:succeeded])
      expect(stack.backend.job(id)).to include(state: :succeeded, output: nil)
      expect(dropped.first).to be > 60_000
    end
  end

  describe "preserve_finished per job" do
    it "overrides the backend's default either way" do
      stack = build_stack({"jobs.gone" => ok_job(preserve_finished: false).new, "jobs.kept" => ok_job.new})
      gone = stack.enqueuer.call("jobs.gone", {}).value!.id
      kept = stack.enqueuer.call("jobs.kept", {}).value!.id
      work_off(stack)
      expect([record_for(gone), record_for(kept)&.dig(:outcome)]).to eq([nil, "succeeded"])

      ephemeral_by_default = build_stack(
        {"jobs.keep" => ok_job(preserve_finished: true).new, "jobs.drop" => ok_job.new}, preserve_finished: false
      )
      keep = ephemeral_by_default.enqueuer.call("jobs.keep", {}).value!.id
      drop = ephemeral_by_default.enqueuer.call("jobs.drop", {}).value!.id
      work_off(ephemeral_by_default)
      expect([record_for(keep)&.dig(:outcome), record_for(drop)]).to eq(["succeeded", nil])
    end

    it "keeps failed jobs, so they can be retried" do
      klass = job do
        config.preserve_finished = false
        define_method(:call) { |**| raise "boom" }
      end
      stack = build_stack({"jobs.x" => klass.new})
      stack.enqueuer.call("jobs.x", {})
      work_off(stack)
      expect(stack.store.admin.counts).to include(failed: 1)
    end
  end

  describe "retention per queue" do
    it "deletes finished jobs past each queue's retention, with * for the rest and nil to keep" do
      stack = build_stack({"jobs.x" => ok_job.new})
      %w[mailers reports audit other].each { |queue| stack.enqueuer.call("jobs.x", {}, queue: queue) }
      work_off(stack)

      stack.clock.advance(7200)
      deleted = stack.store.admin.apply_retention({"mailers" => 3600, "reports" => 10_000, "audit" => nil, "*" => 5000})
      expect(deleted).to eq(2)
      expect(DB[tables[:records]].select_order_map(:queue)).to eq(%w[audit reports])
    end

    it "is validated, and run by dispatchers" do
      expect { Mankai::Jobs::SQL::Options.call(retention: {"x" => 0}) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect(Mankai::Jobs::SQL::Options.call(retention: {mailers: 60})[:retention]).to eq("mailers" => 60)

      stack = build_stack({"jobs.x" => ok_job.new})
      stack.enqueuer.call("jobs.x", {}, queue: "mailers")
      work_off(stack)
      stack.clock.advance(120)

      dispatcher = Mankai::Jobs::SQL::Processes::Dispatcher.new(
        store: stack.store, logger: null_logger, polling_interval: 0.05, retention: {"mailers" => 60}, retention_interval: 0.05
      )
      thread = Thread.new { dispatcher.run }
      begin
        eventually { count(:records).zero? }
      ensure
        dispatcher.stop
        thread.join(5)
      end
    end

    it "clears one queue on request" do
      stack = build_stack({"jobs.x" => ok_job.new})
      %w[a b].each { |queue| stack.enqueuer.call("jobs.x", {}, queue: queue) }
      work_off(stack)
      stack.clock.advance(10)

      expect(stack.backend.clear_finished(older_than: stack.clock.now, queue: "a")).to eq(1)
      expect(DB[tables[:records]].select_map(:queue)).to eq(["b"])
    end
  end

  describe "transactional completion" do
    before do
      DB.create_table?(:jobs_spec_widgets) {
        primary_key :id
        String :name
      }
      DB[:jobs_spec_widgets].delete
    end

    after(:all) { DB.drop_table?(:jobs_spec_widgets) }

    let(:widget_job) do
      job do
        config.transactional = true
        define_method(:call) do |name:, fail: false, steal: false|
          DB[:jobs_spec_widgets].insert(name: name)
          DB[Mankai::Jobs::SQL::Tables.new[:claimed]].delete if steal
          raise "boom" if fail

          Success()
        end
      end
    end

    def run_transactional(stack)
      process_id = stack.store.processes.register(kind: :worker, name: "tx-#{rand(1 << 30)}", pid: Process.pid,
        hostname: "test")
      stack.store.claim(["*"], 10, process_id).map do |record|
        envelope = record.to_envelope
        expect(stack.runner.transactional?(envelope)).to be(true)
        outcome, finished = stack.store.finish_within_transaction(record) { stack.runner.call(envelope) }
        stack.store.finish(record, outcome) unless finished
        [outcome.status, finished]
      end
    end

    it "commits the job's writes and its completion together" do
      stack = build_stack({"jobs.w" => widget_job.new})
      id = stack.enqueuer.call("jobs.w", {name: "a"}).value!.id

      expect(run_transactional(stack)).to eq([[:succeeded, true]])
      expect(DB[:jobs_spec_widgets].select_map(:name)).to eq(["a"])
      expect(record_for(id)[:outcome]).to eq("succeeded")
      expect(count(:claimed)).to eq(0)
    end

    it "rolls back the job's writes when it fails, then records the failure" do
      stack = build_stack({"jobs.w" => widget_job.new})
      id = stack.enqueuer.call("jobs.w", {name: "a", fail: true}).value!.id

      expect(run_transactional(stack)).to eq([[:failed, false]])
      expect(DB[:jobs_spec_widgets].count).to eq(0)
      expect(stack.backend.job(id)[:state]).to eq(:failed)
    end

    it "rolls back the job's writes when its claim was taken away" do
      stack = build_stack({"jobs.w" => widget_job.new})
      stack.enqueuer.call("jobs.w", {name: "a", steal: true})

      expect(run_transactional(stack)).to eq([[:succeeded, false]])
      expect(DB[:jobs_spec_widgets].count).to eq(0)
    end

    it "is used by worker processes" do
      stack = build_stack({"jobs.w" => widget_job.new, "jobs.plain" => ok_job.new}, clock: -> { Time.now.utc })
      stack.enqueuer.call("jobs.w", {name: "ok"})
      stack.enqueuer.call("jobs.w", {name: "bad", fail: true})
      stack.enqueuer.call("jobs.plain", {})

      worker = Mankai::Jobs::SQL::Processes::Worker.new(
        store: stack.store, logger: null_logger, polling_interval: 0.05, queues: ["*"], threads: 2,
        runner: stack.runner, transaction_store: stack.store
      )
      thread = Thread.new { worker.run }
      begin
        eventually { stack.store.admin.counts.values_at(:finished, :failed) == [2, 1] }
      ensure
        worker.stop
        thread.join(5)
      end
      expect(DB[:jobs_spec_widgets].select_map(:name)).to eq(["ok"])
    end
  end

  describe "migrations" do
    let(:prefix) { "mig_" }
    let(:mig_tables) { Mankai::Jobs::SQL::Tables.new(prefix) }

    after { DB.drop_table?(*mig_tables.to_h.values.reverse) }

    def apply_step(index, direction = :up)
      step = Mankai::Jobs::SQL::Migration::STEPS[index]
      source = Mankai::Jobs::SQL::Migration.render(table_prefix: prefix, migration_dsl: "Sequel", step: step)
      eval(source, TOPLEVEL_BINDING).apply(DB, direction) # rubocop:disable Security/Eval
    end

    def columns
      DB.schema(mig_tables[:records], reload: true).map(&:first)
    end

    it "can run twice, as copies, or over the first release's tables" do
      Mankai::Jobs::SQL::Migration.apply(DB, table_prefix: prefix)
      expect { Mankai::Jobs::SQL::Migration.apply(DB, table_prefix: prefix) }.not_to raise_error
      expect { apply_step(1) }.not_to raise_error
      expect(columns).to include(:unique_key, :unique_period, :preserve_finished, :output)
      expect(DB.indexes(mig_tables[:records]).values.count { _1[:columns] == [:unique_key] }).to eq(1)
    end

    it "rolls back, also when run twice" do
      Mankai::Jobs::SQL::Migration.apply(DB, table_prefix: prefix)
      apply_step(1, :down)
      expect { apply_step(1, :down) }.not_to raise_error
      expect(columns).not_to include(:unique_key, :output)

      Mankai::Jobs::SQL::Migration.apply(DB, :down, table_prefix: prefix)
      expect { Mankai::Jobs::SQL::Migration.apply(DB, :down, table_prefix: prefix) }.not_to raise_error
      expect(DB.table_exists?(mig_tables[:records])).to be(false)
    end

    it "leaves the first release's schema working for jobs that use no new feature" do
      apply_step(0)
      registry = Mankai::Jobs::Registry::Map.new({"jobs.x" => ok_job.new})
      clock = SQLSpecHelpers::FakeClock.new
      store = Mankai::Jobs::SQL::Store.new(db: DB, tables: mig_tables, clock: clock)
      builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
      runner = Mankai::Jobs::Runner.new(registry: registry)
      backend = Mankai::Jobs::SQL::Backend.new(store: store, runner: runner, builder: builder, logger: null_logger)
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)

      id = enqueuer.call_many([["jobs.x", {}], ["jobs.x", {n: 1}]]).value!.first.id
      process_id = store.processes.register(kind: :worker, name: "old", pid: Process.pid, hostname: "test")
      store.claim(["*"], 10, process_id).each { store.finish(_1, runner.call(_1.to_envelope)) }
      expect(backend.job(id)).to include(state: :succeeded, output: nil)
    end

    it "installs only missing migrations, and repeated installs change nothing" do
      Dir.mktmpdir do |root|
        out = StringIO.new
        first = Mankai::Jobs::SQL::Migration.install(root: root, out: out, now: Time.utc(2026, 1, 1))
        expect(first.map {
          File.basename(_1)
        }).to eq(%w[20260101000000_create_mankai_jobs_tables.rb 20260101000001_add_mankai_jobs_controls.rb])

        expect(Mankai::Jobs::SQL::Migration.install(root: root, out: out, now: Time.utc(2027, 1, 1))).to eq(first)
        expect(Dir.children(File.join(root, "config/db/migrate")).size).to eq(2)

        # An app installed by the first release gets only the new migration.
        File.delete(first.last)
        added = Mankai::Jobs::SQL::Migration.install(root: root, out: out, now: Time.utc(2027, 1, 1)).last
        expect(File.basename(added)).to eq("20270101000001_add_mankai_jobs_controls.rb")

        # A copied migration is reported, not duplicated again.
        FileUtils.cp(first.first, File.join(root, "config/db/migrate/20280101000000_create_mankai_jobs_tables.rb"))
        Mankai::Jobs::SQL::Migration.install(root: root, out: out)
        expect(out.string).to include("create_mankai_jobs_tables exists 2 times")
        expect(Dir.children(File.join(root, "config/db/migrate")).size).to eq(3)
      end
    end
  end
end
