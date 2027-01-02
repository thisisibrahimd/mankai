# frozen_string_literal: true

RSpec.describe Mankai::Workflows::SQL::Store do
  let(:store) { described_class.new(db: DB) }

  it_behaves_like "a mankai-workflows store"

  it "passes the Minitest StoreContract module" do
    sql_store = store
    harness = Class.new do
      include Mankai::Workflows::Testing::StoreContract

      define_method(:build_store) { sql_store }
      def assert(value, msg = nil) = (raise msg || "Expected truthy" unless value)
      def refute(value, msg = nil) = (raise msg || "Expected falsy" if value)
      def assert_equal(exp, act) = (raise "Expected #{exp.inspect}, got #{act.inspect}" unless exp == act)
      def assert_nil(act) = (raise "Expected nil, got #{act.inspect}" unless act.nil?)
      def refute_nil(act) = (raise "Expected non-nil" if act.nil?)
    end.new

    methods = Mankai::Workflows::Testing::StoreContract.public_instance_methods(false)
    expect(methods).not_to be_empty
    methods.each { |method_name| harness.public_send(method_name) }
  end

  it "stores and reads back run ids using an 8-character custom delimiter" do
    ids = Mankai::Workflows::IDs.new(delimiter: "12345678")
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    run_id = ids.generate_run_id(time: t0)
    expect(run_id.length).to eq(37)

    created = store.create_run(
      workflow_id: "long-delim-1",
      run_id: run_id,
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {"ok" => true},
      started_at: t0
    ).value!

    expect(created.run_id).to eq(run_id)
    expect(store.find_run(run_id).run_id).to eq(run_id)
  end

  it "rolls back events on crash after writing events before transaction commit" do
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "sql-crash-1",
      run_id: ids.generate_run_id(time: t0),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: t0
    ).value!

    expect {
      store.transaction do
        store.append_events(
          run.run_id,
          [{type: Mankai::Workflows::Engine::Events::ACTIVITY_SCHEDULED, data: {"key" => "activities.x"},
            recorded_at: t0 + 1}]
        )
        raise "worker crash before job finishes"
      end
    }.to raise_error(RuntimeError, /worker crash/)

    expect(store.load_events(run.run_id).map(&:seq)).to eq([1])
    expect(store.find_run(run.run_id).history_length).to eq(1)
  end

  it "handles concurrent duplicate starts without aborting the caller's transaction" do
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    first = store.create_run(
      workflow_id: "pg-conflict-1",
      run_id: ids.generate_run_id(time: t0),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: t0
    ).value!

    inside_tx_ok = false
    conflict_result = nil
    DB.transaction do
      conflict_result = store.create_run(
        workflow_id: "pg-conflict-1",
        run_id: ids.generate_run_id(time: t0 + 1),
        type: "demo",
        queue: Mankai::Workflows::DEFAULT_QUEUE,
        input: {},
        started_at: t0 + 1,
        id_conflict: :fail
      )
      # Subsequent query inside the same transaction must still succeed (not PG::InFailedSqlTransaction)
      inside_tx_ok = !store.find_open_run("pg-conflict-1").nil?
    end

    expect(conflict_result).to eq(Dry::Monads::Failure[:already_started, first.run_id])
    expect(inside_tx_ok).to be(true)
  end

  it "serializes a signal racing a timer on the same run with consecutive event seqs" do
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "race-1",
      run_id: ids.generate_run_id(time: t0),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: t0
    ).value!
    store.create_timer(run_id: run.run_id, seq: 2, fire_at: t0 + 10)

    barrier = Queue.new
    t_signal = Thread.new do
      barrier.pop
      store.with_open_run_lock("race-1") do |open_run|
        store.append_events(
          open_run.run_id,
          [{type: Mankai::Workflows::Engine::Events::SIGNAL_RECEIVED,
            data: {"signal_id" => ids.generate_signal_id, "name" => "go", "payload" => nil},
            recorded_at: t0 + 10}]
        )
      end
    end
    t_timer = Thread.new do
      barrier.pop
      store.with_open_run_lock("race-1") do |open_run|
        if store.fire_timer(run_id: open_run.run_id, seq: 2)
          store.append_events(
            open_run.run_id,
            [{type: Mankai::Workflows::Engine::Events::TIMER_FIRED, data: {"scheduled_seq" => 2},
              recorded_at: t0 + 10}]
          )
        end
      end
    end

    2.times { barrier << :go }
    [t_signal, t_timer].each(&:join)

    events = store.load_events(run.run_id)
    expect(events.map(&:seq)).to eq([1, 2, 3])
    expect(events.map(&:type)).to contain_exactly("WorkflowStarted", "SignalReceived", "TimerFired")
  end

  it "discards duplicate activity claims and late completions after timeout" do
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "fence-sql-1",
      run_id: ids.generate_run_id(time: t0),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: t0
    ).value!
    store.create_activity(
      run_id: run.run_id, seq: 2, key: "activities.work", queue: "default",
      retry_policy: Mankai::Workflows::RetryPolicy.new(max_attempts: 2).to_h,
      timeouts: Mankai::Workflows::Timeouts.new(start_to_close: 30).to_h,
      scheduled_at: t0
    )

    claims = Array.new(4) {
      Thread.new { store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: t0 + 1) }
    }.filter_map(&:value)
    expect(claims.length).to eq(1)

    expect(
      store.reschedule_activity_attempt(
        run_id: run.run_id, seq: 2, attempt: 1, next_attempt: 2,
        scheduled_at: t0 + 31, last_error: {"type" => "timeout"}
      )
    ).to be(true)

    expect(
      store.complete_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, closed_at: t0 + 35)
    ).to be(false)
  end

  it "works cleanly after Process.fork on a pre-constructed store" do
    skip "Process.fork unavailable" unless Process.respond_to?(:fork)

    pre_constructed = described_class.new(db: DB)
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    parent_run = pre_constructed.create_run(
      workflow_id: "fork-parent",
      run_id: ids.generate_run_id(time: t0),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: t0
    ).value!

    DB.disconnect
    reader, writer = IO.pipe
    pid = Process.fork do
      reader.close
      child_run = pre_constructed.create_run(
        workflow_id: "fork-child",
        run_id: ids.generate_run_id(time: t0 + 1),
        type: "demo",
        queue: Mankai::Workflows::DEFAULT_QUEUE,
        input: {},
        started_at: t0 + 1
      ).value!
      writer.puts("#{pre_constructed.find_run(parent_run.run_id)&.workflow_id}:#{child_run.workflow_id}")
      writer.close
      DB.disconnect
      exit!(0)
    end
    writer.close
    output = reader.read.strip
    reader.close
    _, status = Process.wait2(pid)

    expect(status.exitstatus).to eq(0)
    expect(output).to eq("fork-parent:fork-child")
    expect(pre_constructed.find_latest_run("fork-child")).not_to be_nil
  end

  it "raises ConfigurationError when db is not a Sequel::Database" do
    ["sqlite://tmp/foo.db", 123, Object.new, nil].each do |bad_db|
      expect { described_class.new(db: bad_db) }.to raise_error(Mankai::Workflows::ConfigurationError)
    end
  end

  it "serializes concurrent with_open_run_lock read-then-write threads without SQLite lock-upgrade errors" do
    ids = Mankai::Workflows::IDs.new
    now = Time.utc(2026, 6, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "lock-race-1",
      run_id: ids.generate_run_id(time: now),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: now
    ).value!

    threads = Array.new(6) do |i|
      Thread.new do
        store.with_open_run_lock("lock-race-1") do |open_run|
          store.append_events(open_run.run_id, [{type: "SignalReceived", data: {"n" => i}, recorded_at: now + i}])
        end
      end
    end
    threads.each(&:join)

    expect(store.load_events(run.run_id).length).to eq(7)
  end

  [
    [nil, nil],
    [nil, :utc],
    [:local, nil]
  ].each do |db_tz, app_tz|
    it "normalizes timestamps accurately in UTC under TZ=America/New_York with Sequel [#{db_tz.inspect}, #{app_tz.inspect}]" do
      previous_tz = ENV.fetch("TZ", nil)
      previous_sequel_db_tz = Sequel.database_timezone
      previous_sequel_app_tz = Sequel.application_timezone
      previous_inst_tz = DB.timezone
      begin
        ENV["TZ"] = "America/New_York"
        Sequel.database_timezone = db_tz
        Sequel.application_timezone = app_tz
        DB.timezone = db_tz

        t0 = Time.utc(2026, 6, 1, 15, 30, 0)
        ids = Mankai::Workflows::IDs.new
        wf_id = "tz-check-#{db_tz || "nil"}-#{app_tz || "nil"}"
        run = store.create_run(
          workflow_id: wf_id,
          run_id: ids.generate_run_id(time: t0),
          type: "demo",
          queue: Mankai::Workflows::DEFAULT_QUEUE,
          input: {},
          execution_deadline: t0 + 60,
          started_at: t0
        ).value!

        loaded = store.find_run(run.run_id)
        expect(loaded.started_at.utc?).to be(true)
        expect(loaded.started_at.to_i).to eq(t0.to_i)
        expect(loaded.execution_deadline.to_i).to eq((t0 + 60).to_i)

        store.update_run(
          run.run_id,
          status: Mankai::Workflows::Status::COMPLETED,
          close_reason: "completed",
          closed_at: t0 + 10,
          updated_at: t0 + 10
        )
        expect(store.delete_expired_closed_runs(before: t0 + 5, batch_size: 10)).to eq(0)
        expect(store.delete_expired_closed_runs(before: t0 + 15, batch_size: 10)).to eq(1)
      ensure
        Sequel.database_timezone = previous_sequel_db_tz
        Sequel.application_timezone = previous_sequel_app_tz
        DB.timezone = previous_inst_tz
        previous_tz.nil? ? ENV.delete("TZ") : ENV["TZ"] = previous_tz
      end
    end
  end

  it "checks suspended atomically in hold_activity_attempt and fails accepted updates when closing a run" do
    ids = Mankai::Workflows::IDs.new
    now = Time.utc(2026, 7, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "sql-p2-reg-1",
      run_id: ids.generate_run_id(time: now),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: now
    ).value!
    store.create_activity(
      run_id: run.run_id, seq: 2, key: "activities.work", queue: "default",
      retry_policy: {}, timeouts: {}, scheduled_at: now
    )

    # Not suspended -> hold_activity_attempt must return false and leave activity scheduled
    expect(store.hold_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1)).to be(false)
    expect(store.find_activity(run_id: run.run_id, seq: 2).status).to eq("scheduled")

    # Accepted update fails promptly when run closes
    status, _rec = store.create_or_find_update(
      run_id: run.run_id, update_id: "sql-upd-1", name: "op",
      request_digest: "a" * 64, data: {"x" => 1}, created_at: now + 1
    )
    expect(status).to eq(:created)

    # Duplicate update inside an outer transaction returns :existing without aborting transaction
    dup_status = nil
    inside_tx_ok = false
    DB.transaction do
      dup_status, _dup_rec = store.create_or_find_update(
        run_id: run.run_id, update_id: "sql-upd-1", name: "op",
        request_digest: "a" * 64, data: {"x" => 1}, created_at: now + 1
      )
      inside_tx_ok = !store.find_open_run("sql-p2-reg-1").nil?
    end
    expect(dup_status).to eq(:existing)
    expect(inside_tx_ok).to be(true)

    # Appending an event with nil recorded_at normalizes updated_at cleanly
    store.append_events(run.run_id, [{type: "MarkerRecorded", data: {"patch" => "v1"}, recorded_at: nil}])
    expect(store.find_run(run.run_id).updated_at).to be_utc

    store.update_run(
      run.run_id,
      status: Mankai::Workflows::Status::CANCELLED,
      close_reason: "terminated",
      closed_at: now + 5,
      updated_at: now + 5
    )
    upd = store.find_update(update_id: "sql-upd-1")
    expect(upd.status).to eq("faulted")
    expect(upd.reply["detail"]).to include("closed before update completed")
  end

  it "returns :created exactly once when concurrent threads race on create_or_find_update" do
    ids = Mankai::Workflows::IDs.new
    now = Time.utc(2026, 7, 1, 12, 0, 0)
    run = store.create_run(
      workflow_id: "sql-upd-race",
      run_id: ids.generate_run_id(time: now),
      type: "demo",
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      started_at: now
    ).value!

    barrier = Queue.new
    threads = Array.new(4) do
      Thread.new do
        barrier.pop
        store.create_or_find_update(
          run_id: run.run_id, update_id: "race-upd-1", name: "op",
          request_digest: "b" * 64, data: {"k" => "v"}, created_at: now + 1
        ).first
      end
    end
    4.times { barrier << :go }
    outcomes = threads.map(&:value)
    expect(outcomes.count(:created)).to eq(1)
    expect(outcomes.count(:existing)).to eq(3)
  end
end
