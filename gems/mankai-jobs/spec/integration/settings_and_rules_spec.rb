# frozen_string_literal: true

require "tmpdir"

RSpec.describe "settings, concurrency rules, backoff and recurring tasks" do
  describe Mankai::Jobs::Job do
    it "gives subclasses their own copy of settings and inherits contracts" do
      parent = Class.new(described_class) do
        config.queue = "parent"
        contract { required(:id).filled(:integer) }
      end
      child = Class.new(parent) { config.queue = "child" }

      expect([parent.config.queue, child.config.queue, described_class.config.queue]).to eq(%w[parent child default])
      expect(child.contract).to equal(parent.contract)
    end
  end

  describe Mankai::Jobs::Concurrency::Rule do
    it "validates options" do
      expect { described_class.from(limit: 0) }.to raise_error(Mankai::Jobs::ConfigurationError, /limit/)
      expect {
        described_class.from(limit: 1, on_conflict: :wait)
      }.to raise_error(Mankai::Jobs::ConfigurationError, /on_conflict/)
      expect { described_class.from(limit: 1, colour: 1) }.to raise_error(Mankai::Jobs::ConfigurationError, /colour/)
      [Float::NAN, Float::INFINITY, Complex(1, 0), 0, -1].each do |bad|
        expect { described_class.from(limit: 1, duration: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { Mankai::Jobs::Unique::Rule.from(period: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
      end
    end

    it "builds keys from nothing, an argument, or a callable" do
      request = Mankai::Jobs::LockRequest.new(
        job_key: "jobs.x", args: {account_id: 3, region: "eu"}, serialized_args: {}, queue: "default", now: Time.now
      )
      expect(described_class.from(limit: 1).lock_for(request).key).to eq("jobs.x")
      expect(described_class.from(limit: 1, key: :account_id).lock_for(request).key).to eq("jobs.x/3")
      expect(described_class.from(limit: 1, key: ->(a) {
        "#{a[:region]}-#{a[:account_id]}"
      }).lock_for(request).key).to eq("jobs.x/eu-3")
    end
  end

  describe Mankai::Jobs::Backoff do
    it "supports the built-in strategies" do
      expect(described_class.delay(:polynomial, 2)).to eq(18)
      expect(described_class.delay(:exponential, 3)).to eq(12)
      expect(described_class.delay(5, 9)).to eq(5)
      expect(described_class.delay(->(n) { n * 100 }, 2)).to eq(200)
      expect(described_class.delay(10, 1, jitter: 0.5, random: double(rand: 1.0))).to eq(15)
    end
  end

  describe Mankai::Jobs::Recurring do
    it "builds tasks with parsed schedules" do
      tasks = described_class.build(
        "digest" => {job: "jobs.digest", schedule: "0 7 * * *", args: {kind: "daily"}, queue: "low"},
        "sweep" => {"job" => "jobs.sweep", "schedule" => "every 5 minutes"}
      )

      digest = tasks.first
      expect(digest).to have_attributes(key: "digest", job: "jobs.digest", args: {kind: "daily"})
      expect(digest.enqueue_options).to eq(queue: "low")
      expect(digest.next_time(Time.utc(2026, 1, 1, 7, 0, 0))).to eq(Time.utc(2026, 1, 2, 7, 0, 0))
      expect(tasks.last.next_time(Time.utc(2026, 1, 1, 7, 1, 0))).to eq(Time.utc(2026, 1, 1, 7, 5, 0))
    end

    it "treats schedules as UTC unless a zone is given" do
      tasks = described_class.build(
        "digest" => {job: "jobs.digest", schedule: "0 7 * * *"},
        "local" => {job: "jobs.local", schedule: "0 7 * * * America/New_York"}
      )

      expect(tasks.first.cron.zone).to eq("UTC")
      expect(tasks.last.cron.zone).to eq("America/New_York")
    end

    it "reports every invalid task" do
      expect {
        described_class.build("a" => {job: "jobs.a", schedule: "whenever"}, "b" => {schedule: "* * * * *"})
      }.to raise_error(Mankai::Jobs::ConfigurationError, /a: schedule "whenever".*\n.*b: .*job/m)
    end

    it "rejects non-Hash definitions and NUL or invalid UTF-8 keys, jobs, queues, and schedules" do
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)
      expect { described_class.build("bad") }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build("a" => "not-a-hash") }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build(123 => {job: "jobs.a", schedule: "* * * * *"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build(invalid_utf8 => {job: "jobs.a", schedule: "* * * * *"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build("bad\x00key" => {job: "jobs.a", schedule: "* * * * *"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build("a" => {job: "jobs.a\x00", schedule: "* * * * *"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build("a" => {job: "jobs.a", queue: "q\x00", schedule: "* * * * *"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
      expect { described_class.build("a" => {job: "jobs.a", schedule: "* * * * *\x00"}) }
        .to raise_error(Mankai::Jobs::ConfigurationError)
    end

    it "loads one environment from YAML" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "recurring.yml")
        File.write(path, "production:\n  sweep:\n    job: jobs.sweep\n    schedule: every hour\n")

        expect(described_class.load_yaml(path,
          env: :production)).to eq("sweep" => {"job" => "jobs.sweep", "schedule" => "every hour"})
        expect(described_class.load_yaml(path, env: :test)).to eq({})
      end
    end

    it "rejects invalid YAML, non-Hash roots or sections, and disables aliases by default" do
      Dir.mktmpdir do |dir|
        list_path = File.join(dir, "list.yml")
        File.write(list_path, "- a\n- b\n")
        expect { described_class.load_yaml(list_path, env: :production) }
          .to raise_error(Mankai::Jobs::ConfigurationError, /root/)

        bad_section = File.join(dir, "section.yml")
        File.write(bad_section, "production: [1, 2]\n")
        expect { described_class.load_yaml(bad_section, env: :production) }
          .to raise_error(Mankai::Jobs::ConfigurationError, /section/)

        syntax_path = File.join(dir, "syntax.yml")
        File.write(syntax_path, "production: [unterminated\n")
        expect { described_class.load_yaml(syntax_path, env: :production) }
          .to raise_error(Mankai::Jobs::ConfigurationError, /invalid recurring YAML/)

        alias_path = File.join(dir, "aliases.yml")
        File.write(alias_path, "defaults: &d\n  job: jobs.a\n  schedule: '* * * * *'\nproduction:\n  a: *d\n")
        expect { described_class.load_yaml(alias_path, env: :production) }
          .to raise_error(Mankai::Jobs::ConfigurationError, /invalid recurring YAML/)
        expect(described_class.load_yaml(alias_path, env: :production, aliases: true))
          .to eq("a" => {"job" => "jobs.a", "schedule" => "* * * * *"})
      end
    end
  end

  describe Mankai::Jobs::Runtime::ThreadPool do
    it "tracks capacity and calls on_idle when a thread frees up" do
      idled = Queue.new
      pool = described_class.new(2, on_idle: -> { idled << true })
      gate = Queue.new

      pool.post { gate.pop }
      expect(pool.available_capacity).to eq(1)
      pool.post { gate.pop }
      expect { pool.post {} }.to raise_error(ArgumentError)

      2.times { gate << :go }
      2.times { idled.pop }
      expect(pool.available_capacity).to eq(2)
      pool.shutdown
      expect(pool.wait_for_termination(1)).to be(true)
    end

    it "requires a block, restores capacity on closed queue, and survives raising on_error/on_idle hooks" do
      ran = Queue.new
      pool = described_class.new(1, on_error: ->(_) { raise "on_error boom" }, on_idle: -> { raise "on_idle boom" })

      expect { pool.post }.to raise_error(ArgumentError, /block/)
      expect(pool.available_capacity).to eq(1)

      pool.post { raise "job boom" }
      Thread.pass until pool.idle?
      pool.post { ran << :second }
      expect(ran.pop(timeout: 2)).to eq(:second)

      pool.shutdown
      expect(pool.wait_for_termination(2)).to be(true)
      expect(pool.available_capacity).to eq(1)
      expect { pool.post {} }.to raise_error(ClosedQueueError)
      expect(pool.available_capacity).to eq(1)
    end
  end

  describe Mankai::Jobs::Runtime::Sleeper do
    it "returns cleanly when closed concurrently while sleeping" do
      sleeper = described_class.new
      thread = Thread.new { sleeper.sleep(5) }
      Thread.pass until thread.status == "sleep" || !thread.alive?
      sleeper.close

      expect { thread.join(2) }.not_to raise_error
      expect(thread).not_to be_alive
    end
  end

  describe Mankai::Jobs::Runtime::Timer do
    it "does not spawn duplicate threads on repeated start or start after stop, and survives raising on_error" do
      ticks = Queue.new
      timer = described_class.new(0.01, on_error: ->(_) { raise "error hook boom" }) do
        ticks << true
        raise "tick boom"
      end

      begin
        timer.start
        first_thread = timer.instance_variable_get(:@thread)
        timer.start
        expect(timer.instance_variable_get(:@thread)).to equal(first_thread)
        expect(ticks.pop(timeout: 2)).to be(true)
        expect(ticks.pop(timeout: 2)).to be(true)
      ensure
        timer.stop
      end
      expect(first_thread).not_to be_alive

      stopped_timer = described_class.new(5) {}
      stopped_timer.stop
      stopped_timer.start
      expect(stopped_timer.instance_variable_get(:@thread)).to be_nil
    end
  end
end
