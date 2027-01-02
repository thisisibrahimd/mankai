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

  def fork_context
    Mankai::Sockets::Context.new(
      container: nil, clock: -> { Time.now.utc }, logger: nil,
      instrumenter: Mankai::Sockets::Instrumenter::NULL, executor_threads: 1
    )
  end

  def connection_id(db)
    case db.database_type
    when :postgres then db.get(Sequel.function(:pg_backend_pid))
    when :mysql then db.get(Sequel.function(:connection_id))
    else db.synchronize(&:object_id)
    end
  end

  def park_listener(backend)
    in_pause = Queue.new
    resume = Queue.new
    paused = false
    listener = backend.instance_variable_get(:@listener)
    original_tick = listener.method(:tick)
    listener.define_singleton_method(:tick) do
      original_tick.call
      unless paused
        paused = true
        in_pause << true
        resume.pop
      end
    end
    expect(in_pause.pop(timeout: 2)).to be(true)
    resume
  end

  def track_disconnect(db)
    state = [false]
    db.define_singleton_method(:disconnect) do |*args, **kwargs|
      state[0] = true
      super(*args, **kwargs)
    end
    state
  end

  def run_in_fork
    DB.disconnect
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      begin
        writer.write(yield)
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
    [status, result]
  ensure
    reader&.close unless reader&.closed?
  end

  it "does not disconnect the parent's quiet_db when a forked child calls stop" do
    table = Mankai::Sockets::SQL::Backend::DEFAULT_TABLE
    DB[table].delete
    backend = Mankai::Sockets::SQL::Factory.call(
      fork_context, gateway: DB, silence_polling: true, polling_interval: 0.05,
      trim: :inline, trim_every: 10_000
    )
    received = Queue.new
    backend.subscribe("chat:1", ->(message) { received << JSON.parse(message.payload)["body"] })
    backend.start
    resume = park_listener(backend)

    parent_quiet_db = backend.instance_variable_get(:@quiet_db)
    conn_id_before = connection_id(parent_quiet_db)
    disconnect_flag = track_disconnect(parent_quiet_db)

    status, result = run_in_fork do
      backend.stop
      checks = {
        disconnected: disconnect_flag[0],
        listener_nil: backend.instance_variable_get(:@listener).nil?,
        quiet_nil: backend.instance_variable_get(:@quiet_db).nil?,
        pid_nil: backend.instance_variable_get(:@pid).nil?
      }
      checks == {disconnected: false, listener_nil: true, quiet_nil: true, pid_nil: true} ? "ok" : checks.inspect
    end

    expect(status.success?).to be(true)
    expect(result).to eq("ok")
    expect(connection_id(parent_quiet_db)).to eq(conn_id_before)
    expect(parent_quiet_db.pool.size).to be >= 1

    resume << true
    backend.publish("chat:1", JSON.generate(body: "after-fork"))
    expect(received.pop(timeout: 2)).to eq("after-fork")
  ensure
    resume&.push(true)
    backend&.stop
  end

  it "stops a publisher-only child's trimmer on stop without disconnecting the parent's quiet_db" do
    table = Mankai::Sockets::SQL::Backend::DEFAULT_TABLE
    DB[table].delete
    backend = Mankai::Sockets::SQL::Factory.call(
      fork_context, gateway: DB, silence_polling: true, polling_interval: 0.05,
      trim: :thread, trim_every: 1, retention: 60
    )
    received = Queue.new
    backend.subscribe("chat:1", ->(message) { received << JSON.parse(message.payload)["body"] })
    backend.start
    resume = park_listener(backend)

    parent_quiet_db = backend.instance_variable_get(:@quiet_db)
    conn_id_before = connection_id(parent_quiet_db)
    trimmer = backend.instance_variable_get(:@trimmer)
    parent_trimmer_thread = trimmer.instance_variable_get(:@thread)
    expect(parent_trimmer_thread).to be_alive
    disconnect_flag = track_disconnect(parent_quiet_db)

    status, result = run_in_fork do
      backend.publish("chat:1", JSON.generate(body: "from-child"))
      child_trimmer_thread = trimmer.instance_variable_get(:@thread)
      started_in_child = child_trimmer_thread&.alive? == true
      backend.stop
      checks = {
        started_in_child: started_in_child,
        trimmer_stopped: !child_trimmer_thread.alive? && trimmer.instance_variable_get(:@thread).nil?,
        parent_disconnected: disconnect_flag[0],
        listener_nil: backend.instance_variable_get(:@listener).nil?,
        quiet_nil: backend.instance_variable_get(:@quiet_db).nil?
      }
      DB.disconnect
      expected = {
        started_in_child: true, trimmer_stopped: true, parent_disconnected: false,
        listener_nil: true, quiet_nil: true
      }
      checks == expected ? "ok" : checks.inspect
    end

    expect(status.success?).to be(true)
    expect(result).to eq("ok")
    expect(connection_id(parent_quiet_db)).to eq(conn_id_before)
    expect(parent_trimmer_thread).to be_alive

    resume << true
    expect(received.pop(timeout: 2)).to eq("from-child")
  ensure
    resume&.push(true)
    backend&.stop
  end

  it "disconnects only the child's quiet_db when a forked child starts and stops while parent stays started" do
    table = Mankai::Sockets::SQL::Backend::DEFAULT_TABLE
    DB[table].delete
    backend = Mankai::Sockets::SQL::Factory.call(
      fork_context, gateway: DB, silence_polling: true, polling_interval: 0.05,
      trim: :inline, trim_every: 10_000
    )
    backend.start
    resume = park_listener(backend)

    parent_quiet_db = backend.instance_variable_get(:@quiet_db)
    conn_id_before = connection_id(parent_quiet_db)
    parent_disconnect = track_disconnect(parent_quiet_db)

    status, result = run_in_fork do
      backend.start
      child_quiet_db = backend.instance_variable_get(:@quiet_db)
      child_disconnect = track_disconnect(child_quiet_db)
      distinct = !child_quiet_db.equal?(parent_quiet_db)
      backend.stop
      checks = {
        distinct: distinct,
        child_disconnected: child_disconnect[0],
        child_pool_size: child_quiet_db.pool.size,
        parent_disconnected: parent_disconnect[0]
      }
      expected = {distinct: true, child_disconnected: true, child_pool_size: 0, parent_disconnected: false}
      checks == expected ? "ok" : checks.inspect
    end

    expect(status.success?).to be(true)
    expect(result).to eq("ok")
    expect(connection_id(parent_quiet_db)).to eq(conn_id_before)
    expect(parent_quiet_db.pool.size).to be >= 1
  ensure
    resume&.push(true)
    backend&.stop
  end

  it "does not deadlock in a forked child when the parent had a stale @starting_pid" do
    table = Mankai::Sockets::SQL::Backend::DEFAULT_TABLE
    DB[table].delete
    backend = Mankai::Sockets::SQL::Factory.call(
      fork_context, gateway: DB, silence_polling: true, polling_interval: 0.05,
      trim: :inline, trim_every: 10_000
    )
    backend.instance_variable_set(:@starting_pid, Process.pid)

    status, result = run_in_fork do
      received = Queue.new
      backend.subscribe("chat:1", ->(message) { received << JSON.parse(message.payload)["body"] })
      backend.start
      backend.publish("chat:1", JSON.generate(body: "child-ok"))
      delivered = received.pop(timeout: 2)
      backend.stop
      DB.disconnect
      delivered == "child-ok" ? "ok" : "got #{delivered.inspect}"
    end

    expect(status.success?).to be(true)
    expect(result).to eq("ok")
  end
end
