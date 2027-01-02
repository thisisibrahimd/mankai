# frozen_string_literal: true

RSpec.describe "SQL backend transaction_database and sibling mode readers" do
  let(:clock) { -> { Time.now.utc } }

  before do
    DB.create_table?(:jobs_spec_tx_items) do
      primary_key :id
      String :name, null: false
    end
    DB[:jobs_spec_tx_items].delete
  end

  after { DB.drop_table?(:jobs_spec_tx_items) }

  def run_worker_until(backend, &condition)
    supervisor = backend.supervisor(mode: :async, only: [:worker])
    thread = Thread.new { supervisor.run }
    eventually(&condition)
  ensure
    supervisor&.stop
    thread&.join(10)
  end

  it "rolls back writes through transaction_database together with the job's completion on failure" do
    backend_ref = nil
    failing_tx_job = Class.new(Mankai::Jobs::Job) do
      config.transactional = true

      define_method(:call) do |name:|
        backend_ref.transaction_database[:jobs_spec_tx_items].insert(name: name)
        Failure(:boom)
      end
    end

    stack = build_stack({"jobs.tx" => failing_tx_job.new}, clock: clock)
    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, logger: null_logger,
      options: Mankai::Jobs::SQL::Options.call(
        heartbeat_interval: 1, shutdown_timeout: 1,
        workers: [{queues: ["*"], threads: 1, polling_interval: 0.05}], dispatchers: []
      )
    )
    backend_ref = backend

    id = stack.enqueuer.call("jobs.tx", {name: "rolled-back"}).value!.id
    run_worker_until(backend) { backend.counts[:failed] == 1 }

    expect(DB[:jobs_spec_tx_items].count).to eq(0)
    expect(backend.job(id)).to include(id: id, state: :failed)
  end

  it "commits writes through transaction_database, a newly enqueued job, and completion together" do
    backend_ref = nil
    enqueuer_ref = nil

    follow_up_job = Class.new(Mankai::Jobs::Job) do
      def call(**)
        Success()
      end
    end

    tx_job = Class.new(Mankai::Jobs::Job) do
      config.transactional = true

      define_method(:call) do |name:, fail: false|
        backend_ref.transaction_database[:jobs_spec_tx_items].insert(name: name)
        enqueuer_ref.call("jobs.follow_up", {from: name}, queue: "downstream").value!
        fail ? Failure(:rollback_all) : Success()
      end
    end

    stack = build_stack({"jobs.tx" => tx_job.new, "jobs.follow_up" => follow_up_job.new}, clock: clock)
    backend = Mankai::Jobs::SQL::Backend.new(
      store: stack.store, runner: stack.runner, builder: stack.builder, logger: null_logger,
      options: Mankai::Jobs::SQL::Options.call(
        heartbeat_interval: 1, shutdown_timeout: 1,
        workers: [{queues: ["default"], threads: 1, polling_interval: 0.05}], dispatchers: []
      )
    )
    backend_ref = backend
    enqueuer_ref = Mankai::Jobs::Enqueuer.new(builder: stack.builder, backend: backend)

    # Failure rolls back both the table write and the newly enqueued downstream job.
    bad_id = enqueuer_ref.call("jobs.tx", {name: "aborted", fail: true}).value!.id
    run_worker_until(backend) { backend.job(bad_id)[:state] == :failed }
    expect(DB[:jobs_spec_tx_items].count).to eq(0)
    expect(backend.counts[:ready]).to eq(0)

    # Success commits the table write, the newly enqueued downstream job, and completion together.
    good_id = enqueuer_ref.call("jobs.tx", {name: "committed"}).value!.id
    run_worker_until(backend) { backend.job(good_id)[:state] == :succeeded }
    expect(DB[:jobs_spec_tx_items].select_map(:name)).to eq(["committed"])
    expect(backend.counts[:ready]).to eq(1)
    downstream = DB[tables[:records]].where(job: "jobs.follow_up").first
    expect(downstream).not_to be_nil
    expect(JSON.parse(downstream[:args])).to eq("from" => "committed")
  end

  it "returns the app gateway database, not the quiet polling copy or wake-up listener connection" do
    app_db = Sequel.connect(DATABASE_URL, max_connections: 10, logger: null_logger, keep_reference: false)
    registry = Mankai::Jobs::Registry::Map.new({})
    builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
    runner = Mankai::Jobs::Runner.new(registry: registry, clock: clock)
    context = Mankai::Jobs::Context.new(
      builder: builder, runner: runner, clock: clock, logger: null_logger
    )

    backend = Mankai::Jobs::SQL::Factory.call(
      context,
      gateway: app_db,
      silence_polling: true,
      wakeup: :auto,
      heartbeat_interval: 1,
      shutdown_timeout: 1,
      workers: [{queues: ["*"], threads: 1, polling_interval: 0.05}],
      dispatchers: []
    )

    expect(backend.transaction_database).to equal(app_db)
    expect(backend.process_store.db).not_to equal(app_db)
    expect(backend.transaction_database).not_to equal(backend.process_store.db)

    # Even after a worker starts (bringing up the wake-up listener), transaction_database stays app_db.
    supervisor = backend.supervisor(mode: :async, only: [:worker])
    thread = Thread.new { supervisor.run }
    begin
      eventually { count(:processes) >= 2 }
      expect(backend.transaction_database).to equal(app_db)
    ensure
      supervisor.stop
      thread.join(10)
    end
  ensure
    backend&.close
    app_db&.disconnect
  end

  it "exposes in_transaction_mode and on_hung_mode readers matching configured options" do
    context = Mankai::Jobs::Context.new(builder: nil, runner: nil, clock: clock, logger: null_logger)

    default_backend = Mankai::Jobs::SQL::Factory.call(context, gateway: DB)
    expect(default_backend.in_transaction_mode).to eq(:join)
    expect(default_backend.on_hung_mode).to eq(:report)

    custom_backend = Mankai::Jobs::SQL::Factory.call(
      context, gateway: DB, in_transaction: :after_commit, on_hung: :restart
    )
    expect(custom_backend.in_transaction_mode).to eq(:after_commit)
    expect(custom_backend.on_hung_mode).to eq(:restart)

    raise_backend = Mankai::Jobs::SQL::Factory.call(context, gateway: DB, in_transaction: :raise)
    expect(raise_backend.in_transaction_mode).to eq(:raise)
  ensure
    default_backend&.close
    custom_backend&.close
    raise_backend&.close
  end

  it "reflects Store#in_transaction and defaults on_hung_mode when Backend.new is called directly" do
    store = Mankai::Jobs::SQL::Store.new(db: DB, in_transaction: :after_commit)
    backend = Mankai::Jobs::SQL::Backend.new(
      store: store, runner: nil, builder: nil, logger: null_logger, options: {}
    )

    expect(backend.in_transaction_mode).to eq(:after_commit)
    expect(backend.on_hung_mode).to eq(:report)
  ensure
    backend&.close
  end
end
