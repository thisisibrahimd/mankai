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
end
