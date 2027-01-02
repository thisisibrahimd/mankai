# frozen_string_literal: true

require "dry/monitor"

RSpec.describe "job controls: unique, snooze, timeout, output, preserve, transactional" do
  let(:clock) { FakeClock.new }
  let(:log) { StringIO.new }

  def stack(jobs, backend: :memory, notifications: nil)
    registry = Mankai::Jobs::Registry::Map.new(jobs)
    instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    runner = Mankai::Jobs::Runner.new(
      registry: registry, retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock, random: Random.new(1)),
      instrumenter: instrumenter, logger: Logger.new(log), clock: clock
    )
    builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
    backend =
      case backend
      when :memory then Mankai::Jobs::Backends::Memory.new(runner: runner, clock: clock)
      when :inline then Mankai::Jobs::Backends::Inline.new(runner: runner, clock: clock, raise_on_failure: false)
      when :async then Mankai::Jobs::Backends::Async.new(runner: runner, clock: clock, threads: 2)
      end
    enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend, instrumenter: instrumenter)
    Struct.new(:runner, :builder, :backend, :enqueuer, keyword_init: true).new(runner: runner, builder: builder,
      backend: backend, enqueuer: enqueuer)
  end

  def job(&block)
    Class.new(Mankai::Jobs::Job, &block)
  end

  describe "unique jobs" do
    let(:runs) { [] }

    def unique_job(unique, runs: self.runs, result: nil)
      job do
        config.unique = unique
        define_method(:call) do |**args|
          runs << args
          result ? instance_exec(&result) : Success()
        end
      end
    end

    it "rejects an equal job while one is waiting, and accepts it once that one finished" do
      s = stack({"jobs.x" => unique_job({}).new})

      first = s.enqueuer.call("jobs.x", {user_id: 1}).value!
      expect(s.enqueuer.call("jobs.x", {user_id: 1})).to eq(Dry::Monads::Failure[:duplicate, first.id])
      expect(s.enqueuer.call("jobs.x", {user_id: 2})).to be_success

      s.backend.drain
      expect(runs).to eq([{user_id: 1}, {user_id: 2}])
      expect(s.enqueuer.call("jobs.x", {user_id: 1})).to be_success
    end

    it "is keyed by the arguments named in :by, regardless of hash order" do
      s = stack({"jobs.x" => unique_job({by: [:user_id, :kind]}).new})

      expect(s.enqueuer.call("jobs.x", {user_id: 1, kind: "a", note: "x"})).to be_success
      expect(s.enqueuer.call("jobs.x", {kind: "a", note: "y", user_id: 1}).failure.first).to eq(:duplicate)
      expect(s.enqueuer.call("jobs.x", {user_id: 1, kind: "b"})).to be_success
    end

    it "supports a single argument name and a callable" do
      by_name = stack({"jobs.x" => unique_job({by: :user_id}).new})
      expect(by_name.enqueuer.call("jobs.x", {user_id: 1, n: 1})).to be_success
      expect(by_name.enqueuer.call("jobs.x", {user_id: 1, n: 2}).failure.first).to eq(:duplicate)

      by_block = stack({"jobs.x" => unique_job({by: ->(args) { args[:email].downcase }}).new})
      expect(by_block.enqueuer.call("jobs.x", {email: "Ada@x"})).to be_success
      expect(by_block.enqueuer.call("jobs.x", {email: "ada@X"}).failure.first).to eq(:duplicate)
    end

    it "tells queues apart only with queue: true" do
      plain = stack({"jobs.x" => unique_job({}).new})
      expect(plain.enqueuer.call("jobs.x", {}, queue: "a")).to be_success
      expect(plain.enqueuer.call("jobs.x", {}, queue: "b").failure.first).to eq(:duplicate)

      per_queue = stack({"jobs.x" => unique_job({queue: true}).new})
      expect(per_queue.enqueuer.call("jobs.x", {}, queue: "a")).to be_success
      expect(per_queue.enqueuer.call("jobs.x", {}, queue: "b")).to be_success
    end

    it "with a period, keeps counting a succeeded job until the period ends" do
      s = stack({"jobs.x" => unique_job({period: 3600}).new})

      s.enqueuer.call("jobs.x", {})
      s.backend.drain
      expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      clock.advance(3600)
      expect(s.enqueuer.call("jobs.x", {})).to be_success
    end

    it "keeps the key through retries, and releases it when the job fails for good" do
      failing = unique_job({}, result: -> { Failure(:nope) })
      failing.config.max_attempts = 2
      s = stack({"jobs.x" => failing.new})

      s.enqueuer.call("jobs.x", {})
      expect(s.backend.drain.map(&:status)).to eq([:retry])
      expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      expect(s.backend.drain(now: clock.now + 10_000).map(&:status)).to eq([:failed])
      expect(s.enqueuer.call("jobs.x", {})).to be_success
    end

    it "skips duplicates in call_many, reporting them in place" do
      s = stack({"jobs.x" => unique_job({by: :id}).new})
      s.enqueuer.call("jobs.x", {id: 1})

      results = s.enqueuer.call_many([["jobs.x", {id: 1}], ["jobs.x", {id: 2}]]).value!
      expect(results.first).to be_a(Mankai::Jobs::Unique::Duplicate)
      expect(results.last).to be_a(Mankai::Jobs::Envelope)
      expect(s.backend.enqueued.size).to eq(2)
    end

    it "does not run after_enqueue for a duplicate" do
      calls = []
      klass = unique_job({})
      klass.after_enqueue { |envelope| calls << envelope.id }
      s = stack({"jobs.x" => klass.new})

      s.enqueuer.call("jobs.x", {})
      s.enqueuer.call("jobs.x", {})
      expect(calls.size).to eq(1)
    end

    it "is enforced by the inline and async backends" do
      inline = stack({"jobs.x" => unique_job({period: 60}).new}, backend: :inline)
      expect(inline.enqueuer.call("jobs.x", {})).to be_success
      expect(inline.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)

      gate = Queue.new
      slow = job do
        config.unique = {}
        define_method(:call) { |**| gate.pop && Success() }
      end
      async = stack({"jobs.x" => slow.new}, backend: :async)
      begin
        expect(async.enqueuer.call("jobs.x", {})).to be_success
        expect(async.enqueuer.call("jobs.x", {}).failure.first).to eq(:duplicate)
        gate << true
        expect(async.backend.wait_until_idle(timeout: 5)).to be(true)
        expect(async.enqueuer.call("jobs.x", {})).to be_success
        gate << true
        async.backend.wait_until_idle(timeout: 5)
      ensure
        async.backend.close
      end
    end

    it "rejects invalid settings when enqueuing" do
      s = stack({"jobs.x" => unique_job({by: "user_id"}).new})
      expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:invalid_options)

      s = stack({"jobs.x" => unique_job({period: 0}).new})
      expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:invalid_options)

      s = stack({"jobs.x" => unique_job({by: :missing}).new})
      expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:invalid_options)
    end

    it "fails with :unserializable_args when a :by callable returns cyclic, overly deep, binary, or invalid UTF-8 values" do
      cyclic = []
      cyclic << cyclic
      too_deep = (Mankai::Jobs::Serializer::MAX_DEPTH + 1).times.reduce(1) { |acc, _| {"a" => acc} }
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)

      [cyclic, too_deep, "\xFF".b, invalid_utf8].each do |bad_value|
        s = stack({"jobs.x" => unique_job({by: ->(_args) { bad_value }}).new})
        expect(s.enqueuer.call("jobs.x", {}).failure.first).to eq(:unserializable_args)
        expect(s.backend.enqueued).to be_empty
      end
    end
  end

  describe "snooze" do
    it "runs the job again later without using up an attempt" do
      seen = []
      klass = job do
        config.max_attempts = 1
        define_method(:call) do |envelope:|
          seen << [envelope.attempts, envelope.metadata["snoozes"]]
          seen.size < 3 ? snooze(30) : Success()
        end
      end
      events = []
      notifications = Dry::Monitor::Notifications.new(:test)
      %i[snooze retry].each do |name|
        notifications.register_event(:"mankai.jobs.#{name}")
        notifications.subscribe(:"mankai.jobs.#{name}") { events << name }
      end
      s = stack({"jobs.x" => klass.new}, notifications: notifications)

      s.enqueuer.call("jobs.x", {})
      first = s.backend.drain
      expect(first.map { [_1.status, _1.snoozed?, _1.retry_at - clock.now] }).to eq([[:retry, true, 30]])
      expect(s.backend.drain).to eq([]) # not due yet

      s.backend.drain(now: clock.now + 30)
      s.backend.drain(now: clock.now + 60)
      expect(seen).to eq([[0, nil], [0, 1], [0, 2]])
      expect(events).to eq([:snooze, :snooze])
    end

    it "rejects a negative wait" do
      klass = job { define_method(:call) { |**| snooze(-1) } }
      outcome = stack({"jobs.x" => klass.new}).tap { _1.enqueuer.call("jobs.x", {}) }.backend.drain.first
      expect(outcome.error.class_name).to eq("ArgumentError")
    end
  end

  describe "timeout" do
    it "raises JobTimeoutError when a job checks its time limit after it ran out, which retry rules match" do
      klass = job do
        config.timeout = 0.05
        retry_on Mankai::Jobs::JobTimeoutError, attempts: 2, wait: 1
        define_method(:call) do |time_limit:, **|
          sleep 0.06
          time_limit.check!
          Success()
        end
      end
      s = stack({"jobs.x" => klass.new})
      s.enqueuer.call("jobs.x", {})

      outcome = s.backend.drain.first
      expect([outcome.status, outcome.error.class_name]).to eq([:retry, "Mankai::Jobs::JobTimeoutError"])
      expect(outcome.error.message).to match(/ran longer than its 0.05s timeout/)
    end

    it "never interrupts a run: a job that doesn't check finishes late and succeeds" do
      klass = job do
        config.timeout = 0.02
        define_method(:call) do |**|
          sleep 0.05
          Success(:late)
        end
      end
      outcome = stack({"jobs.x" => klass.new}).tap { _1.enqueuer.call("jobs.x", {}) }.backend.drain.first
      expect([outcome.status, outcome.value]).to eq([:succeeded, Dry::Monads::Success(:late)])
    end

    it "gives the remaining time to jobs that declare time_limit:, and nil without a timeout" do
      seen = []
      limited = job do
        config.timeout = 30
        define_method(:call) { |time_limit:, **| seen << time_limit.remaining }
      end
      unlimited = job { define_method(:call) { |time_limit:, **| seen << time_limit.remaining } }
      s = stack({"jobs.limited" => limited.new, "jobs.unlimited" => unlimited.new})
      s.enqueuer.call("jobs.limited", {})
      s.enqueuer.call("jobs.unlimited", {})
      s.backend.drain

      expect(seen.first).to be_within(1).of(30)
      expect(seen.last).to be_nil
    end

    it "leaves fast runs alone" do
      klass = job do
        config.timeout = 5
        define_method(:call) { |**| Success(:ok) }
      end
      expect(stack({"jobs.x" => klass.new}).tap {
        _1.enqueuer.call("jobs.x", {})
      }.backend.drain.map(&:status)).to eq([:succeeded])
    end

    it "fails for good with an invalid timeout" do
      klass = job do
        config.timeout = "soon"
        config.max_attempts = 5
        define_method(:call) { |**| Success() }
      end
      outcome = stack({"jobs.x" => klass.new}).tap { _1.enqueuer.call("jobs.x", {}) }.backend.drain.first
      expect([outcome.status, outcome.error.class_name]).to eq([:failed, "Mankai::Jobs::ConfigurationError"])
    end
  end

  describe "recorded output" do
    it "keeps the value of a successful run when asked to" do
      recording = job do
        config.record_output = true
        define_method(:call) { |n:| Success({"double" => n * 2, "at" => [1, 2]}) }
      end
      plain_value = job do
        config.record_output = true
        define_method(:call) { |**| 42 }
      end
      silent = job { define_method(:call) { |**| Success("x") } }
      s = stack({"jobs.a" => recording.new, "jobs.b" => plain_value.new, "jobs.c" => silent.new})

      s.enqueuer.call("jobs.a", {n: 2})
      s.enqueuer.call("jobs.b", {})
      s.enqueuer.call("jobs.c", {})
      expect(s.backend.drain.map(&:output)).to eq([{"double" => 4, "at" => [1, 2]}, 42, nil])
    end

    it "logs and skips output that is not JSON-safe, and the job still succeeds" do
      klass = job do
        config.record_output = true
        define_method(:call) { |**| Success(Object.new) }
      end
      outcome = stack({"jobs.x" => klass.new}).tap { _1.enqueuer.call("jobs.x", {}) }.backend.drain.first
      expect([outcome.status, outcome.output]).to eq([:succeeded, nil])
      expect(log.string).to include("not recording output job=jobs.x")
    end

    it "logs and skips cyclic, overly deep, binary, and invalid UTF-8 outputs without retrying" do
      cyclic = []
      cyclic << cyclic
      too_deep = (Mankai::Jobs::Serializer::MAX_DEPTH + 1).times.reduce(1) { |acc, _| {"a" => acc} }
      invalid_utf8 = "\xC3\x28".dup.force_encoding(Encoding::UTF_8)

      [cyclic, too_deep, "\xFF".b, invalid_utf8].each do |bad_output|
        log.truncate(0)
        log.rewind
        klass = job do
          config.record_output = true
          config.max_attempts = 3
          define_method(:call) { |**| Success(bad_output) }
        end

        outcome = stack({"jobs.x" => klass.new}).tap { _1.enqueuer.call("jobs.x", {}) }.backend.drain.first
        expect([outcome.status, outcome.output]).to eq([:succeeded, nil])
        expect(log.string).to include("not recording output job=jobs.x")
      end
    end
  end

  describe "preserve_finished" do
    it "is carried by the envelope" do
      ephemeral = job do
        config.preserve_finished = false
        define_method(:call) { |**| Success() }
      end
      default = job { define_method(:call) { |**| Success() } }
      s = stack({"jobs.e" => ephemeral.new, "jobs.d" => default.new})

      expect(s.enqueuer.call("jobs.e", {}).value!.preserve_finished).to be(false)
      expect(s.enqueuer.call("jobs.d", {}).value!.preserve_finished).to be_nil
    end
  end

  describe "transactional" do
    it "is reported by the runner, and refuses resumable steps" do
      klass = job do
        config.transactional = true
        define_method(:call) { |steps:| Success() }
      end
      plain = job { define_method(:call) { |**| Success() } }
      s = stack({"jobs.t" => klass.new, "jobs.p" => plain.new})

      t = s.enqueuer.call("jobs.t", {}).value!
      expect(s.runner.transactional?(t)).to be(true)
      expect(s.runner.transactional?(s.enqueuer.call("jobs.p", {}).value!)).to be(false)
      expect(s.runner.transactional?(t.with(job: "jobs.gone"))).to be(false)

      outcome = s.backend.drain.find { _1.envelope.id == t.id }
      expect([outcome.status, outcome.error.class_name]).to eq([:failed, "Mankai::Jobs::ConfigurationError"])
    end
  end

  it "keeps envelopes built without the new fields working" do
    envelope = Mankai::Jobs::Envelope.new(
      id: "1", job: "jobs.x", args: {}, queue: "default", priority: 0, scheduled_at: nil,
      attempts: 0, enqueued_at: clock.now, concurrency: nil
    )
    expect([envelope.unique, envelope.preserve_finished, envelope.metadata]).to eq([nil, nil, {}])
  end
end
