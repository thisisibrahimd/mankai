# frozen_string_literal: true

require "logger"
require "stringio"
require "tmpdir"

RSpec.describe "Mankai::Jobs::SQL timezone consistency" do
  def with_tz(zone, database_timezone: nil, application_timezone: nil)
    previous_tz = ENV.fetch("TZ", nil)
    previous_db_tz = Sequel.database_timezone
    previous_app_tz = Sequel.application_timezone
    ENV["TZ"] = zone
    Sequel.database_timezone = database_timezone
    Sequel.application_timezone = application_timezone
    yield
  ensure
    Sequel.database_timezone = previous_db_tz
    Sequel.application_timezone = previous_app_tz
    if previous_tz.nil?
      ENV.delete("TZ")
    else
      ENV["TZ"] = previous_tz
    end
  end

  def with_temp_sqlite(timezone:)
    Dir.mktmpdir do |dir|
      path = File.join(dir, "tz_test.sqlite3")
      db = Sequel.connect("sqlite://#{path}")
      db.timezone = timezone
      Mankai::Jobs::SQL::Migration.apply(db)
      yield db
    ensure
      db&.disconnect
    end
  end

  def build_clock(initial = Time.utc(2027, 1, 2, 12, 0, 0))
    Class.new do
      attr_reader :now

      def initialize(time)
        @now = time
      end

      def call
        @now
      end

      def advance(seconds)
        @now += seconds
      end
    end.new(initial)
  end

  let(:unique_job) do
    Class.new(Mankai::Jobs::Job) do
      config.unique = {by: :n, period: 3600}
      def call(n:)
        Success(n)
      end
    end
  end

  describe "Factory.quiet_copy and timezone warnings" do
    it "preserves db.timezone and defaults to :utc when unconfigured" do
      with_tz("America/New_York", database_timezone: nil) do
        with_temp_sqlite(timezone: nil) do |db|
          copy = Mankai::Jobs::SQL::Factory.quiet_copy(db)
          expect(copy.timezone).to eq(:utc)
        ensure
          copy&.disconnect
        end

        with_temp_sqlite(timezone: :local) do |db|
          copy = Mankai::Jobs::SQL::Factory.quiet_copy(db)
          expect(copy.timezone).to eq(:local)
        ensure
          copy&.disconnect
        end

        with_temp_sqlite(timezone: :utc) do |db|
          copy = Mankai::Jobs::SQL::Factory.quiet_copy(db)
          expect(copy.timezone).to eq(:utc)
        ensure
          copy&.disconnect
        end
      end
    end

    it "warns when neither db.timezone nor Sequel.database_timezone is set" do
      with_tz("America/New_York", database_timezone: nil) do
        with_temp_sqlite(timezone: nil) do |db|
          out = StringIO.new
          logger = Logger.new(out)
          Mankai::Jobs::SQL::Factory.warn_about_timezone(db, logger)
          expect(out.string).to include("database connection has no timezone configured")
        end

        with_temp_sqlite(timezone: :utc) do |db|
          out = StringIO.new
          logger = Logger.new(out)
          Mankai::Jobs::SQL::Factory.warn_about_timezone(db, logger)
          expect(out.string).to be_empty
        end
      end
    end
  end

  %w[America/New_York Asia/Tokyo].each do |tz|
    [nil, :local, :utc].each do |db_tz|
      context "under TZ=#{tz} with db.timezone=#{db_tz.inspect}" do
        it "keeps scheduled dispatch, process pruning, unique period release, and queue latency accurate" do
          with_tz(tz, database_timezone: nil, application_timezone: nil) do
            with_temp_sqlite(timezone: db_tz) do |db|
              clock = build_clock
              registry = Mankai::Jobs::Registry::Map.new("jobs.u" => unique_job.new)
              builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
              runner = Mankai::Jobs::Runner.new(registry: registry, clock: clock)
              tables = Mankai::Jobs::SQL::Tables.new("jobs_")
              store = Mankai::Jobs::SQL::Store.new(
                db: db, tables: tables, clock: clock, preserve_finished: true,
                rescuer: ->(env, err) { runner.recover(env, err) }
              )
              backend = Mankai::Jobs::SQL::Backend.new(
                store: store, runner: runner, builder: builder, recurring: [],
                logger: nil, clock: clock, options: Mankai::Jobs::SQL::Options.call({})
              )
              enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)

              # 1. Future scheduled job stays scheduled (no premature run under Asia/Tokyo)
              #    and dispatches cleanly when due (no infinite loop under America/New_York).
              expect(enqueuer.call("jobs.u", {n: 1}, wait: 3600)).to be_success
              expect(store.admin.counts).to include(ready: 0, scheduled: 1)
              expect(store.dispatch_scheduled).to eq(0)

              clock.advance(3600)
              expect(store.dispatch_scheduled).to eq(1)
              expect(store.admin.counts).to include(ready: 1, scheduled: 0)
              expect(store.dispatch_scheduled).to eq(0)

              # 2. Queue latency reflects real wait time rather than timezone offset.
              clock.advance(45)
              queue_info = store.admin.queues.find { |q| q[:name] == "default" }
              expect(queue_info[:latency]).to be_within(1).of(45)

              # 3. Dead process pruning works accurately at alive_threshold.
              pid = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
              expect(store.processes.prune(alive_threshold: 60)).to eq(0)
              clock.advance(61)
              expect(store.processes.prune(alive_threshold: 60)).to eq(1)
              expect(store.processes.find(id: pid)).to be_nil

              # 4. Unique period does not expire prematurely (Asia/Tokyo) or stay stuck (New_York).
              worker_id = store.processes.register(kind: :worker, name: "w2", pid: 2, hostname: "h")
              record = store.claim(["*"], 1, worker_id).first
              outcome = runner.call(record.to_envelope)
              expect(store.finish(record, outcome, process_id: worker_id, claim_id: record.claim_id)).to be(true)

              enqueuer.call("jobs.u", {n: 2})
              record2 = store.claim(["*"], 1, worker_id).first
              outcome2 = runner.call(record2.to_envelope)
              expect(store.finish(record2, outcome2, process_id: worker_id, claim_id: record2.claim_id)).to be(true)

              # First job's period is over, second job's 3600s period is still active.
              expect(store.release_unique_keys).to eq(1)
              expect(store.release_unique_keys).to eq(0)

              clock.advance(3600)
              expect(store.release_unique_keys).to eq(1)
            end
          end
        end
      end
    end
  end
end
