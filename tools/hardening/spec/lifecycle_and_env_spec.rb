# frozen_string_literal: true

require "dry/monitor"
require "dry/system"
require_relative "spec_helper"

RSpec.describe "Layer 5: Lazy Boot, Provider Contracts, Post-Fork Safety & Timezone Matrix" do
  let(:probes) { Mankai::Hardening::Probes }

  describe "Uniform ProviderSource lazy-boot & retry-safety contracts" do
    it "mankai-jobs ProviderSource boots lazily, picks up late notifications, retries safely, and stops cleanly" do
      probes.assert_no_leaked_threads do
        container = Class.new(Dry::System::Container)
        container.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure do |config|
            config.backend = :memory
            config.jobs_namespace = ""
          end
        end

        provider = container.providers[:queue]
        source = provider.source
        source.prepare

        # Late registration of notifications between prepare and start must be picked up on start.
        notifications = Dry::Monitor::Notifications.new(:hardening_jobs)
        container.register("notifications", notifications)

        # Invalid config raises ConfigurationError without partial registration.
        expect { source.start }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect(source.provider_container.key?("queue.enqueuer")).to be(false)

        # Fixing config and retrying start succeeds, spawns 0 threads, and registers events.
        source.config.jobs_namespace = "jobs"
        threads_before = Thread.list.to_set
        source.start
        expect(Thread.list.to_set - threads_before).to be_empty
        expect(source.provider_container.key?("queue.enqueuer")).to be(true)
        expect { notifications.subscribe(:"mankai.jobs.enqueue") { nil } }.not_to raise_error

        # Stop is idempotent.
        source.stop
        source.stop
      end
    end

    it "mankai-cache ProviderSource boots lazily, picks up late notifications, retries safely, and stops cleanly" do
      probes.assert_no_leaked_threads do
        container = Class.new(Dry::System::Container)
        container.register_provider(:cache, from: :mankai_cache, source: :cache) do
          configure do |config|
            config.store = :memory
            config.max_key_size = 1
          end
        end

        provider = container.providers[:cache]
        source = provider.source
        source.prepare

        notifications = Dry::Monitor::Notifications.new(:hardening_cache)
        container.register("notifications", notifications)

        expect { source.start }.to raise_error(Mankai::Cache::ConfigurationError)
        expect(source.provider_container.key?("cache")).to be(false)

        source.config.max_key_size = 250
        threads_before = Thread.list.to_set
        source.start
        expect(Thread.list.to_set - threads_before).to be_empty
        expect(source.provider_container.key?("cache")).to be(true)
        expect { notifications.subscribe(:"mankai.cache.read") { nil } }.not_to raise_error

        source.stop
        source.stop
      end
    end

    it "mankai-sockets ProviderSource boots lazily, picks up late notifications, retries safely, and stops cleanly" do
      probes.assert_no_leaked_threads do
        container = Class.new(Dry::System::Container)
        channel_class = Class.new(Mankai::Sockets::Channel)
        container.register("channels.chat", channel_class.new)
        container.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
          configure do |config|
            config.backend = :memory
            config.allow_anonymous = true
            config.allowed_origins = nil
            config.channels = {"chat" => "channels.chat"}
          end
        end

        provider = container.providers[:sockets]
        source = provider.source
        source.prepare

        notifications = Dry::Monitor::Notifications.new(:hardening_sockets)
        container.register("notifications", notifications)

        expect { source.start }.to raise_error(Mankai::Sockets::ConfigurationError)
        expect(source.provider_container.key?("sockets.server")).to be(false)

        source.config.allowed_origins = :same_origin
        threads_before = Thread.list.to_set
        source.start
        expect(Thread.list.to_set - threads_before).to be_empty
        expect(source.provider_container.key?("sockets.server")).to be(true)
        expect { notifications.subscribe(:"mankai.sockets.connect") { nil } }.not_to raise_error

        source.stop
        source.stop
      end
    end
  end

  describe "Post-fork safety contracts", if: Process.respond_to?(:fork) do
    def run_in_fork
      reader, writer = IO.pipe
      pid = fork do
        reader.close
        result = yield
        Marshal.dump({ok: true, value: result}, writer)
      rescue Exception => exception # rubocop:disable Lint/RescueException
        Marshal.dump({ok: false, error: "#{exception.class}: #{exception.message}"}, writer)
      ensure
        writer.close
        exit!(0)
      end

      writer.close
      raw = reader.read
      reader.close
      Process.waitpid(pid)

      data = Marshal.load(raw) # rubocop:disable Security/MarshalLoad
      raise "Forked child failed: #{data[:error]}" unless data[:ok]

      data[:value]
    end

    it "resets inherited Wakeup::Hub parent subscribers in forked children" do
      hub = Mankai::Jobs::SQL::Wakeup::Hub.new
      parent_called = false
      hub.subscribe(->(_queues) { parent_called = true })

      child_called = run_in_fork do
        seen = []
        hub.subscribe(->(queues) { seen << queues })
        hub.send(:deliver, ["default"])
        {parent_called: parent_called, child_seen: seen}
      end

      expect(child_called[:parent_called]).to be(false)
      expect(child_called[:child_seen]).to eq([["default"]])
    end

    it "rebuilds Jobs::SQL::Backend#process_store in child without disconnecting parent pool", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "jobs_fork") do |sandbox|
        app_store = Mankai::Jobs::SQL::Store.new(db: sandbox.db)
        parent_disconnects = 0
        builds = 0

        builder = lambda do
          builds += 1
          pid = Process.pid
          fake_db = Class.new do
            attr_reader :owner_pid

            def initialize(owner_pid, &on_disconnect)
              @owner_pid = owner_pid
              @on_disconnect = on_disconnect
            end

            def disconnect
              @on_disconnect.call
            end
          end.new(pid) { parent_disconnects += 1 if pid == Process.pid }
          Data.define(:db, :owner_pid).new(db: fake_db, owner_pid: pid)
        end

        backend = Mankai::Jobs::SQL::Backend.new(
          store: app_store, runner: Object.new, builder: Object.new, logger: nil,
          process_store_builder: builder
        )

        parent_ps = backend.process_store
        expect(parent_ps.owner_pid).to eq(Process.pid)

        # Disconnect SQLite before fork to avoid fork warnings.
        sandbox.db.disconnect
        child_info = run_in_fork do
          child_ps = backend.process_store
          rebuilt = !child_ps.equal?(parent_ps) && child_ps.owner_pid == Process.pid
          backend.close
          {rebuilt: rebuilt, parent_disconnects_in_child: parent_disconnects}
        end

        expect(child_info[:rebuilt]).to be(true)
        expect(parent_disconnects).to eq(0)
        expect(backend.process_store).to equal(parent_ps)
      end
    end

    it "resets Cache::SQL::Store expiry state in forked children and runs child expiry cleanly", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :cache, tag: "cache_fork") do |sandbox|
        store = Mankai::Cache::SQL::Store.new(
          db: sandbox.db,
          expiry: :inline,
          max_age: 10,
          expiry_batch_size: 2
        )
        store.write("before_fork", "v1".b, expires_at: nil)

        sandbox.db.disconnect
        child_ok = run_in_fork do
          store.write("in_child", "v2".b, expires_at: nil)
          val = store.read("in_child")
          store.close
          val == "v2".b
        ensure
          sandbox.db.disconnect
        end

        expect(child_ok).to be(true)
        expect(store.read("in_child")).to eq("v2".b)
        store.close
      end
    end

    it "allows Sockets::SQL::Backend to start and stop cleanly after a fork without leaking parent state", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :sockets, tag: "sockets_fork") do |sandbox|
        options = Mankai::Sockets::SQL::Options.call(polling_interval: 0.05, trim: :inline)
        backend = Mankai::Sockets::SQL::Backend.new(
          db: sandbox.db,
          table: options[:table],
          clock: -> { Time.now.utc },
          instrumenter: Mankai::Sockets::Instrumenter::NULL,
          options: options,
          quiet_db: sandbox.db
        )

        # Publish before fork (no threads spawned yet).
        id1 = backend.publish("chat:fork", '{"msg":"parent"}')
        expect(id1).to be_positive

        sandbox.db.disconnect
        child_id = run_in_fork do
          backend.start
          id2 = backend.publish("chat:fork", '{"msg":"child"}')
          backend.stop
          id2
        ensure
          sandbox.db.disconnect
        end

        expect(child_id).to be > id1
      end
    end
  end

  describe "Timezone & Sequel.default_timezone matrix", :sql do
    let(:zones) { %w[America/New_York Asia/Tokyo UTC] }
    let(:sequel_timezones) { [nil, :utc] }

    it "keeps Jobs::SQL::Store timestamps UTC and queue latencies non-negative across TZ and Sequel timezone configs" do
      Mankai::Hardening::SQLSandbox.with_database(schema: :jobs, tag: "jobs_tz") do |sandbox|
        zones.each do |tz|
          sequel_timezones.each do |seq_tz|
            probes.with_timezone(tz, database_timezone: seq_tz, application_timezone: seq_tz) do
              sandbox.reset
              now = Time.utc(2027, 6, 15, 14, 30, 0)
              store = Mankai::Jobs::SQL::Store.new(db: sandbox.db, clock: -> { now })

              env = Mankai::Jobs::Envelope.new(
                id: "job_tz_1", job: "jobs.tz", args: {}, queue: "tz_q", priority: 0,
                scheduled_at: nil, attempts: 0, enqueued_at: now, concurrency: nil
              )
              store.push_many([env])

              # Advance clock 45s so negative UTC offsets cannot mask timezone skew via clamp(0, nil).
              now += 45
              queues = store.admin.queues
              tz_q = queues.find { |q| q[:name] == "tz_q" }
              expect(tz_q).not_to be_nil
              expect(tz_q[:latency]).to be_within(1).of(45),
                "skewed latency (#{tz_q[:latency]}s, expected ~45s) in TZ=#{tz}, sequel_tz=#{seq_tz.inspect}"
            end
          end
        end
      end
    end

    it "expires Cache::SQL::Store entries accurately with Float epoch and Time across TZ and Sequel configs" do
      Mankai::Hardening::SQLSandbox.with_database(schema: :cache, tag: "cache_tz") do |sandbox|
        zones.each do |tz|
          sequel_timezones.each do |seq_tz|
            probes.with_timezone(tz, database_timezone: seq_tz, application_timezone: seq_tz) do
              sandbox.reset
              created = Time.utc(2027, 6, 15, 12, 0, 0)
              store = Mankai::Cache::SQL::Store.new(
                db: sandbox.db,
                max_age: 60,
                expiry: :inline,
                clock: -> { created }
              )

              store.write("tz_key", "payload".b, expires_at: nil)

              # 30 seconds later (Float epoch and local Time): must NOT expire.
              expect(store.cleanup((created + 30).to_f)).to eq(0)
              expect(store.cleanup((created + 30).getlocal)).to eq(0)
              expect(store.read("tz_key")).to eq("payload".b)

              # 120 seconds later (Float epoch): MUST expire.
              expect(store.cleanup((created + 120).to_f)).to eq(1)
              expect(store.read("tz_key")).to be_nil

              # 120 seconds later (local Time): MUST expire.
              store.write("tz_local_key", "payload".b, expires_at: nil)
              expect(store.cleanup((created + 120).getlocal)).to eq(1)
              expect(store.read("tz_local_key")).to be_nil
            end
          end
        end
      end
    end
  end
end
