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
end
