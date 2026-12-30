# frozen_string_literal: true

RSpec.describe "forking a SQL backend" do
  it "starts a listener in the child process" do
    # Writable SQLite connections must not be inherited across a fork.
    DB.disconnect
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      begin
        child_db = Sequel.connect(DATABASE_URL, max_connections: 2)
        backend = Mankai::Sockets::SQL::Backend.new(
          db: child_db, table: Mankai::Sockets::SQL::Backend::DEFAULT_TABLE,
          clock: -> { Time.now.utc }, instrumenter: Mankai::Sockets::Instrumenter::NULL,
          options: Mankai::Sockets::SQL::Options.call({}), quiet_db: child_db
        )
        backend.start
        listener = backend.instance_variable_get(:@listener).instance_variable_get(:@thread)
        writer.write(listener&.alive? ? "started" : "missing")
      rescue StandardError => exception
        writer.write("error: #{exception.class}: #{exception.message}")
      ensure
        writer.close
      end
      exit!(0)
    end
    writer.close
    result = reader.read
    _, status = Process.waitpid2(pid)
    expect(status.success?).to be(true)
    expect(result).to eq("started")
  end

  it "trims in the child when the parent started trimming before the fork" do
    table = Mankai::Sockets::SQL::Backend::DEFAULT_TABLE
    DB[table].delete
    trimmer = Mankai::Sockets::SQL::Trimmer.new(
      db: DB, table: table, retention: 60, batch_size: 10, clock: -> { Time.now.utc },
      instrumenter: Mankai::Sockets::Instrumenter::NULL, mode: :thread
    )
    trimmer.start
    DB.disconnect
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      begin
        3.times { DB[table].insert(stream_hash: 1, stream: "chat", payload: "{}", created_at: Time.now.utc - 120) }
        trimmer.call
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
        sleep 0.01 until DB[table].empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        writer.write("left #{DB[table].count}")
        trimmer.stop
      rescue StandardError => exception
        writer.write("error: #{exception.class}: #{exception.message}")
      ensure
        writer.close
      end
      exit!(0)
    end
    writer.close
    result = reader.read
    _, status = Process.waitpid2(pid)
    expect(status.success?).to be(true)
    expect(result).to eq("left 0")
  ensure
    trimmer&.stop
  end

  it "builds a fresh quiet_db in the child when Factory.call ran before the fork" do
    context = Mankai::Sockets::Context.new(
      container: nil, clock: -> { Time.now.utc }, logger: nil,
      instrumenter: Mankai::Sockets::Instrumenter::NULL, executor_threads: 1
    )
    backend = Mankai::Sockets::SQL::Factory.call(context, gateway: DB, silence_polling: true)
    expect(backend.instance_variable_get(:@quiet_db)).to be_nil

    backend.start
    parent_quiet_id = backend.instance_variable_get(:@quiet_db).object_id
    backend.stop
    DB.disconnect

    reader, writer = IO.pipe
    pid = fork do
      reader.close
      begin
        backend.start
        child_quiet = backend.instance_variable_get(:@quiet_db)
        rebuilt = child_quiet.object_id != parent_quiet_id
        writer.write(rebuilt ? "rebuilt" : "reused")
        backend.stop
      rescue StandardError => exception
        writer.write("error: #{exception.class}: #{exception.message}")
      ensure
        writer.close
      end
      exit!(0)
    end
    writer.close
    result = reader.read
    _, status = Process.waitpid2(pid)
    expect(status.success?).to be(true)
    expect(result).to eq("rebuilt")
  end
end
