# frozen_string_literal: true

# A forked child must never inherit an open connection: on SQLite the sqlite3 gem closes it with a
# warning, and on PostgreSQL or MySQL several children would share one socket.
RSpec.describe "connections across fork", if: Process.respond_to?(:fork) do
  let(:clock) { -> { Time.now.utc } }
  let(:stack) { build_stack({"jobs.x" => Class.new(Mankai::Jobs::Job) { def call(**) = nil }.new}, clock: clock) }
  let(:marker) { File.join(Dir.tmpdir, "mankai-jobs-fork-#{Process.pid}-#{rand(1 << 30)}") }

  after { File.delete(marker) if File.exist?(marker) }

  it "disconnects the app's database, not only the polling pool, before forking a worker" do
    # The app's own database, separate from the polling pool, as with silence_polling.
    app_db = Sequel.connect(DATABASE_URL, **CONNECTION_OPTIONS)
    app_db.disconnect
    path = marker
    backend = Mankai::Jobs::SQL::Backend.new(
      store: Mankai::Jobs::SQL::Store.new(db: app_db, clock: clock),
      process_store: stack.store,
      runner: stack.runner, builder: stack.builder, logger: null_logger, clock: clock,
      options: Mankai::Jobs::SQL::Options.call(
        heartbeat_interval: 1, dispatchers: [], scheduler: false,
        workers: [{queues: ["*"], threads: 1, polling_interval: 0.05}],
        hooks: {
          # Like a booted app, the supervisor holds a connection to the app's database...
          supervisor_start: ->(_process) { app_db.test_connection },
          # ...and each worker records how many of those connections it inherited.
          worker_start: ->(_process) { File.write(path, app_db.pool.size.to_s) }
        }
      )
    )

    DB.disconnect
    pid = fork do
      backend.run(mode: :fork)
      exit!(0)
    end

    begin
      eventually(timeout: 15) { File.exist?(path) && !File.read(path).empty? }
      expect(File.read(path)).to eq("0")
    ensure
      Process.kill("TERM", pid)
      Process.wait(pid)
      app_db.disconnect
    end
  end

  it "builds process_store concurrently without holding its lock and disconnects losing pools" do
    entered = Queue.new
    release = Queue.new
    disconnected = Queue.new

    builder = lambda do
      entered << true
      release.pop
      db = Object.new
      db.define_singleton_method(:disconnect) { disconnected << db.object_id }
      Struct.new(:db).new(db)
    end

    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, process_store_builder: builder,
      runner: stack.runner, builder: stack.builder, logger: null_logger, clock: clock
    )

    t1 = Thread.new { backend.process_store }
    t2 = Thread.new { backend.process_store }
    2.times { entered.pop }
    2.times { release << true }

    s1 = t1.value
    s2 = t2.value
    expect(s1).to equal(s2)
    expect(disconnected.pop(timeout: 2)).not_to eq(s1.db.object_id)

    backend.close
    expect(disconnected.pop(timeout: 2)).to eq(s1.db.object_id)
  end

  it "rebuilds process_store in a forked child and does not close the parent's pool" do
    built_pids = []
    disconnected_pids = []
    builder = lambda do
      pid = Process.pid
      built_pids << pid
      db = Object.new
      db.define_singleton_method(:disconnect) { disconnected_pids << pid }
      Struct.new(:db).new(db)
    end

    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, process_store_builder: builder,
      runner: stack.runner, builder: stack.builder, logger: null_logger, clock: clock
    )
    parent_store = backend.process_store

    DB.disconnect
    reader, writer = IO.pipe
    rebuild_pid = fork do
      reader.close
      child_store = backend.process_store
      rebuilt = !child_store.equal?(parent_store)
      parent_untouched = disconnected_pids.empty?
      backend.close
      writer.write("#{rebuilt},#{parent_untouched},#{disconnected_pids == [Process.pid]}")
      writer.close
      exit!(0)
    end
    writer.close
    rebuild_result = reader.read
    reader.close
    Process.wait(rebuild_pid)
    expect(rebuild_result).to eq("true,true,true")

    DB.disconnect
    close_reader, close_writer = IO.pipe
    close_pid = fork do
      close_reader.close
      backend.close
      close_writer.write(disconnected_pids.empty?.to_s)
      close_writer.close
      exit!(0)
    end
    close_writer.close
    close_result = close_reader.read
    close_reader.close
    Process.wait(close_pid)
    expect(close_result).to eq("true")

    backend.close
    expect(disconnected_pids).to eq([Process.pid])
  end
end
