# frozen_string_literal: true

require "dry/monitor"

RSpec.describe "hung jobs" do
  let(:gate) { Queue.new }
  let(:events) { Queue.new }
  let(:reports) { Queue.new }
  let(:clock) { -> { Time.now.utc } }

  # Blocks until the spec pushes to the gate; retried by rule when recorded as hung.
  let(:blocking) do
    gate = self.gate
    Class.new(Mankai::Jobs::Job) do
      retry_on Mankai::Jobs::JobTimeoutError, attempts: 3, wait: 60
      define_method(:call) { |**| Success(gate.pop) }
    end
  end

  let(:stack) do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    notifications.subscribe(:"mankai.jobs.hung") { |event| events << event.payload }
    build_stack({"jobs.blocking" => blocking.new}, clock: clock,
      runner_options: {instrumenter: instrumenter, error_reporter: ->(error, **) { reports << error }})
  end

  def worker(**options)
    Mankai::Jobs::SQL::Processes::Worker.new(
      store: stack.store, logger: null_logger, queues: ["*"], threads: 2, polling_interval: 0.05, runner: stack.runner,
      shutdown_timeout: 0, hung_after: 0.2, hung_grace: 1, **options
    )
  end

  it "reports a hung run once and leaves it claimed with on_hung: :report" do
    stack.enqueuer.call("jobs.blocking", {})
    process = worker
    thread = Thread.new { process.run }

    payload = events.pop(timeout: 10)
    expect(payload).to include(envelope: an_object_having_attributes(job: "jobs.blocking"), time_limit: nil)
    expect(reports.pop(timeout: 1)).to be_a(Mankai::Jobs::JobHungError)
    expect(stack.store.admin.counts).to include(claimed: 1)
    expect(thread).to be_alive

    gate << :done
    eventually { stack.store.admin.counts[:finished] == 1 }
    expect(events).to be_empty
  ensure
    process&.stop
    thread&.join(10)
  end

  it "retries the hung job through its rules and stops with on_hung: :restart, ignoring its late result" do
    envelope = stack.enqueuer.call("jobs.blocking", {}).value!
    process = worker(on_hung: :restart)
    thread = Thread.new { process.run }

    expect(thread.join(10)).to be_truthy
    expect(stack.store.admin.counts).to include(claimed: 0, scheduled: 1, finished: 0)
    expect(stack.store.admin.job(envelope.id)).to include(attempts: 1, state: :scheduled)
    expect(count(:processes)).to eq(0)

    gate << :late
    sleep 0.1
    expect(stack.store.admin.counts).to include(scheduled: 1, finished: 0)
  end

  it "starts a new worker after a restart" do
    stack.enqueuer.call("jobs.blocking", {})
    options = Mankai::Jobs::SQL::Options.call(
      heartbeat_interval: 1, shutdown_timeout: 0, hung_after: 0.2, hung_grace: 1, on_hung: :restart,
      workers: [{queues: ["*"], threads: 1, polling_interval: 0.05}], dispatchers: []
    )
    backend = Mankai::Jobs::SQL::Backend.new(store: stack.store, runner: stack.runner, builder: stack.builder,
      logger: null_logger, options: options)
    supervisor = backend.supervisor(mode: :async)
    thread = Thread.new { supervisor.run }

    first = eventually { DB[tables[:processes]].where(kind: "worker").get(:id) }
    eventually do
      ids = DB[tables[:processes]].where(kind: "worker").select_map(:id)
      ids.any? && !ids.include?(first)
    end
    expect(stack.store.admin.counts).to include(scheduled: 1)
  ensure
    gate << :done
    supervisor&.stop
    thread&.join(10)
  end

  it "validates the options" do
    expect { Mankai::Jobs::SQL::Options.call(on_hung: :kill) }
      .to raise_error(Mankai::Jobs::ConfigurationError, /on_hung.*report, restart/)
    expect { Mankai::Jobs::SQL::Options.call(hung_after: -1) }.to raise_error(Mankai::Jobs::ConfigurationError, /hung_after/)
    expect { Mankai::Jobs::SQL::Options.call(hung_grace: nil) }.to raise_error(Mankai::Jobs::ConfigurationError, /hung_grace/)
    expect(Mankai::Jobs::SQL::Options.call({}).values_at(:hung_after, :hung_grace, :on_hung)).to eq([3600, 60, :report])
    expect(Mankai::Jobs::SQL::Options.call(hung_after: nil)[:hung_after]).to be_nil
  end
end
