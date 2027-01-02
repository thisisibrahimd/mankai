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
      db = Sequel.connect("sqlite://#{path}", keep_reference: false)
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

  let(:failing_job) do
    Class.new(Mankai::Jobs::Job) do
      def call
        raise "boom"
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

  describe "Database#normalize_time" do
    it "handles Time, DateTime, offset/naive String, and nil across application_timezone settings" do
      require "date"

      with_tz("Asia/Tokyo", database_timezone: nil, application_timezone: :utc) do
        with_temp_sqlite(timezone: nil) do |db|
          database = Mankai::Jobs::SQL::Database.new(
            db: db, tables: Mankai::Jobs::SQL::Tables.new("jobs_"),
            clock: -> { Time.now.utc }, instrumenter: Mankai::Jobs::Instrumenter::NULL
          )

          expect(database.normalize_time(nil)).to be_nil
          expect(database.normalize_time("2027-01-02 12:00:00.500000")).to eq(Time.utc(2027, 1, 2, 12, 0, 0.5r))
          expect(database.normalize_time("2027-01-02 21:00:00+09:00")).to eq(Time.utc(2027, 1, 2, 12, 0, 0))
          expect(database.normalize_time(DateTime.new(2027, 1, 2, 12, 0, 0.5r))).to eq(Time.utc(2027, 1, 2, 12, 0, 0.5r))

          # Simulated SQLite/PG output under application_timezone = :utc on unconfigured db
          shifted_utc = Time.local(2027, 1, 2, 13, 0, 0.5r).getutc
          expect(database.normalize_time(shifted_utc)).to eq(Time.utc(2027, 1, 2, 13, 0, 0.5r))
        end
      end
    end
  end

  db_timezones = [nil, :local, :utc].freeze
  app_timezones = [nil, :utc, :local].freeze

  %w[America/New_York Asia/Tokyo].each do |tz|
    db_timezones.each do |db_tz|
      app_timezones.each do |app_tz|
        context "with TZ=#{tz}, db.timezone=#{db_tz.inspect}, and application_timezone=#{app_tz.inspect}" do
          it "keeps scheduled dispatch, sub-second timing, pruning, unique release, latency, and admin accurate" do
            with_tz(tz, database_timezone: nil, application_timezone: app_tz) do
              with_temp_sqlite(timezone: db_tz) do |db|
                clock = build_clock(Time.utc(2027, 1, 2, 12, 0, 0.5r))
                registry = Mankai::Jobs::Registry::Map.new("jobs.u" => unique_job.new, "jobs.f" => failing_job.new)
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

                # 1. Sub-second future wait must stay scheduled until due.
                subsec_env = enqueuer.call("jobs.u", {n: 0}, wait: 0.4).value!
                expect(store.admin.counts).to include(ready: 0, scheduled: 1)
                expect(store.dispatch_scheduled).to eq(0)
                expect(store.admin.job(subsec_env.id)[:scheduled_at]).to eq(Time.utc(2027, 1, 2, 12, 0, 0.9r))
                clock.advance(0.4)
                expect(store.dispatch_scheduled).to eq(1)
                expect(store.admin.counts).to include(ready: 1, scheduled: 0)

                worker_id = store.processes.register(kind: :worker, name: "w0", pid: 99, hostname: "h")
                subsec_record = store.claim(["*"], 1, worker_id).first
                store.finish(subsec_record, runner.call(subsec_record.to_envelope),
                  process_id: worker_id, claim_id: subsec_record.claim_id)
                store.processes.deregister(worker_id)

                # 2. Hour-long future wait stays scheduled and dispatches cleanly without spinning.
                expect(enqueuer.call("jobs.u", {n: 1}, wait: 3600)).to be_success
                expect(store.admin.counts).to include(ready: 0, scheduled: 1)
                expect(store.dispatch_scheduled).to eq(0)

                clock.advance(3600)
                expect(store.dispatch_scheduled).to eq(1)
                expect(store.admin.counts).to include(ready: 1, scheduled: 0)
                expect(store.dispatch_scheduled).to eq(0)

                # 3. Queue latency reflects real wait time rather than timezone offset.
                clock.advance(45)
                queue_info = store.admin.queues.find { |q| q[:name] == "default" }
                expect(queue_info[:latency]).to be_within(1).of(45)

                # 4. Dead process pruning works accurately at alive_threshold.
                pid = store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
                expect(store.processes.prune(alive_threshold: 60)).to eq(0)
                clock.advance(61)
                expect(store.processes.prune(alive_threshold: 60)).to eq(1)
                expect(store.processes.find(id: pid)).to be_nil

                # 5. Unique period and clear_finished/clear_failed with local (non-UTC) older_than.
                worker_id = store.processes.register(kind: :worker, name: "w2", pid: 2, hostname: "h")
                record = store.claim(["*"], 1, worker_id).first
                expect(store.finish(record, runner.call(record.to_envelope),
                  process_id: worker_id, claim_id: record.claim_id)).to be(true)

                enqueuer.call("jobs.u", {n: 2})
                record2 = store.claim(["*"], 1, worker_id).first
                expect(store.finish(record2, runner.call(record2.to_envelope),
                  process_id: worker_id, claim_id: record2.claim_id)).to be(true)

                expect(store.release_unique_keys).to eq(2)
                expect(store.release_unique_keys).to eq(0)

                local_cutoff_past = (clock.now - 3600).getlocal
                expect(store.admin.clear_finished(older_than: local_cutoff_past)).to eq(1)
                expect(store.admin.clear_finished(older_than: local_cutoff_past)).to eq(0)

                failed_env = enqueuer.call("jobs.f").value!
                failed_rec = store.claim(["*"], 1, worker_id).first
                store.finish(failed_rec, runner.call(failed_rec.to_envelope),
                  process_id: worker_id, claim_id: failed_rec.claim_id)
                failed_row = store.admin.failed_jobs.first
                expect(failed_row[:uuid]).to eq(failed_env.id)
                expect(failed_row[:enqueued_at]).to be_utc
                expect(failed_row[:created_at]).to be_utc
                expect(store.admin.clear_failed(older_than: (clock.now - 3600).getlocal)).to eq(0)

                clock.advance(3600)
                expect(store.release_unique_keys).to eq(1)
                expect(store.admin.clear_failed(older_than: (clock.now - 60).getlocal)).to eq(1)
              end
            end
          end
        end
      end
    end
  end

  it "preserves exact UTC scheduled_at across America/New_York DST spring-forward gap" do
    with_tz("America/New_York", database_timezone: nil, application_timezone: nil) do
      with_temp_sqlite(timezone: nil) do |db|
        # 2027-03-14 02:30:00 does not exist in America/New_York local wall-clock (clocks jump 02:00 -> 03:00).
        clock = build_clock(Time.utc(2027, 3, 14, 1, 30, 0))
        registry = Mankai::Jobs::Registry::Map.new("jobs.u" => unique_job.new)
        builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
        runner = Mankai::Jobs::Runner.new(registry: registry, clock: clock)
        store = Mankai::Jobs::SQL::Store.new(db: db, tables: Mankai::Jobs::SQL::Tables.new("jobs_"), clock: clock)
        backend = Mankai::Jobs::SQL::Backend.new(
          store: store, runner: runner, builder: builder, recurring: [],
          logger: nil, clock: clock, options: Mankai::Jobs::SQL::Options.call({})
        )
        enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)

        expect(enqueuer.call("jobs.u", {n: 1}, at: Time.utc(2027, 3, 14, 2, 30, 0))).to be_success
        expect(store.dispatch_scheduled).to eq(0)

        clock.advance(3600) # 2027-03-14 02:30:00 UTC — must be due right now, not shifted to 03:30 UTC!
        expect(store.dispatch_scheduled).to eq(1)
        expect(store.admin.counts).to include(ready: 1, scheduled: 0)
      end
    end
  end

  it "keeps push and quiet_copy process_store consistent under Factory.call with silence_polling: true" do
    with_tz("Asia/Tokyo", database_timezone: nil, application_timezone: nil) do
      with_temp_sqlite(timezone: nil) do |db|
        clock = build_clock(Time.utc(2027, 1, 2, 12, 0, 0))
        registry = Mankai::Jobs::Registry::Map.new("jobs.u" => unique_job.new)
        builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
        runner = Mankai::Jobs::Runner.new(registry: registry, clock: clock)
        context = Mankai::Jobs::Context.new(
          container: nil, builder: builder, runner: runner, recurring: [],
          logger: Logger.new(StringIO.new), instrumenter: Mankai::Jobs::Instrumenter::NULL, clock: clock
        )
        backend = Mankai::Jobs::SQL::Factory.call(
          context,
          gateway: db, silence_polling: true, wakeup: :poll
        )
        enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)

        expect(enqueuer.call("jobs.u", {n: 1}, wait: 3600)).to be_success
        process_store = backend.process_store
        expect(process_store.dispatch_scheduled).to eq(0)

        clock.advance(3600)
        expect(process_store.dispatch_scheduled).to eq(1)
        worker_id = process_store.processes.register(kind: :worker, name: "w", pid: 1, hostname: "h")
        expect(process_store.claim(["*"], 1, worker_id).size).to eq(1)
      ensure
        backend&.close
      end
    end
  end
end
