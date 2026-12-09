# frozen_string_literal: true

require "tmpdir"

# Fails the suite when a forked child inherits a writable SQLite connection. The sqlite3 gem only
# warns, from inside the child, and closes the connection; on PostgreSQL or MySQL the same mistake
# shares one socket between processes. Children append the warning to a file, because they can't
# fail an example themselves, and the parent checks the file once every example has run.
INHERITED_CONNECTION_LOG = File.join(Dir.tmpdir, "mankai_jobs_inherited_connections_#{Process.pid}.log")
File.delete(INHERITED_CONNECTION_LOG) if File.exist?(INHERITED_CONNECTION_LOG)

module RecordInheritedConnections
  def warn(message, *, **)
    if message.include?("inherited from a forked process")
      File.write(INHERITED_CONNECTION_LOG, "pid #{Process.pid}: #{message.strip}\n", mode: "a")
    end
    super
  end
end
Warning.singleton_class.prepend(RecordInheritedConnections)

RSpec.configure do |config|
  config.after(:suite) do
    next unless File.exist?(INHERITED_CONNECTION_LOG)

    warnings = File.read(INHERITED_CONNECTION_LOG)
    File.delete(INHERITED_CONNECTION_LOG)
    raise "a forked child inherited open database connections; disconnect them before forking:\n#{warnings}"
  end
end
