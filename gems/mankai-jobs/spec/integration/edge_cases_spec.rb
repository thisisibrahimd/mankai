# frozen_string_literal: true

require "dry/system"
require "dry/monitor"

# Edge cases: errors that are not StandardErrors, retry bounds, middleware, logging,
# instrumentation, enqueue options and provider wiring.
RSpec.describe "edge cases" do
  let(:clock) { FakeClock.new }

  def envelope(job, args = {}, attempts: 0)
    Mankai::Jobs::Envelope.new(
      id: "id", job: job, args: args, queue: "default", priority: 0,
      scheduled_at: nil, attempts: attempts, enqueued_at: clock.now, concurrency: nil
    )
  end

  def runner_for(jobs, **options)
    Mankai::Jobs::Runner.new(
      registry: Mankai::Jobs::Registry::Map.new(jobs),
      retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock),
      **options
    )
  end

  describe "errors that are not StandardErrors" do
    let(:jobs) do
      {
        "jobs.recursion" => Class.new(Mankai::Jobs::Job) {
          def call(**)
            recurse
          end

          def recurse
            recurse
          end
        }.new,
        "jobs.not_implemented" => Class.new(Mankai::Jobs::Job) {
          def call(**)
            raise(NotImplementedError, "later")
          end
        }.new,
        "jobs.exits" => Class.new(Mankai::Jobs::Job) {
          def call(**)
            exit(1)
          end
        }.new
      }
    end

    it "records a stack overflow as a job failure instead of crashing the worker thread" do
      outcome = runner_for(jobs).call(envelope("jobs.recursion"))

      expect(outcome).to be_failed
      expect(outcome.error).to have_attributes(class_name: "SystemStackError", message: "stack level too deep")
    end

    it "records ScriptErrors such as NotImplementedError" do
      expect(runner_for(jobs).call(envelope("jobs.not_implemented")).error.class_name).to eq("NotImplementedError")
    end

    it "records a job that calls exit, rather than exiting the worker" do
      expect(runner_for(jobs).call(envelope("jobs.exits")).error.class_name).to eq("SystemExit")
    end

    it "still lets interrupts through" do
      job = Class.new(Mankai::Jobs::Job) {
        def call(**)
          raise(Interrupt)
        end
      }.new

      expect { runner_for({"jobs.int" => job}).call(envelope("jobs.int")) }.to raise_error(Interrupt)
    end
  end

  describe "retries" do
    let(:job_class) do
      Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 2
        config.backoff = 2.5
        config.jitter = 0
        def call(**)
          retry_later(:busy, wait: 1)
        end
      end
    end

    it "bounds retry_later by max_attempts" do
      runner = runner_for({"jobs.x" => job_class.new})

      expect(runner.call(envelope("jobs.x"))).to have_attributes(status: :retry, retry_at: clock.now + 1)
      expect(runner.call(envelope("jobs.x", attempts: 1))).to be_failed
    end

    it "supports fractional backoff without jitter" do
      job_class.class_eval {
        def call(**)
          Failure(:x)
        end
      }

      expect(runner_for({"jobs.x" => job_class.new}).call(envelope("jobs.x")).retry_at).to eq(clock.now + 2.5)
    end

    it "keeps jitter within its bound" do
      delays = Array.new(200) { Mankai::Jobs::Backoff.delay(10, 1, jitter: 0.5) }

      expect(delays.min).to be >= 10
      expect(delays.max).to be <= 15
      expect(delays.uniq.size).to be > 1
    end

    it "rejects an unknown backoff" do
      expect { Mankai::Jobs::Backoff.delay(:fibonacci, 1) }.to raise_error(Mankai::Jobs::ConfigurationError)
    end
  end

  describe "middleware" do
    let(:job) {
      Class.new(Mankai::Jobs::Job) {
        def call(n:)
          n.zero? ? raise(ArgumentError, "zero") : Success(n * 2)
        end
      }.new
    }

    it "passes the job's return value back through the chain" do
      passthrough = Object.new
      def passthrough.call(_envelope, _job)
        yield
      end

      outcome = runner_for({"jobs.double" => job}, middleware: [passthrough]).call(envelope("jobs.double", {"n" => 2}))
      expect(outcome.value).to eq(Dry::Monads::Success(4))
    end

    it "treats an error raised by middleware like a job error" do
      broken = Object.new
      def broken.call(*)
        raise(IOError, "middleware broke")
      end

      outcome = runner_for({"jobs.double" => job}, middleware: [broken]).call(envelope("jobs.double", {"n" => 2}))
      expect(outcome.error.class_name).to eq("IOError")
    end

    it "logs start, finish and errors" do
      io = StringIO.new
      logging = Mankai::Jobs::Middleware::Logging.new(logger: Logger.new(io))
      runner = runner_for({"jobs.double" => job}, middleware: [logging])

      runner.call(envelope("jobs.double", {"n" => 2}))
      runner.call(envelope("jobs.double", {"n" => 0}))

      expect(io.string).to match(/\[mankai-jobs\] start job=jobs\.double id=id queue=default attempt=1/)
        .and match(/\[mankai-jobs\] done job=jobs\.double id=id queue=default attempt=1 duration_ms=\d+/)
        .and match(/\[mankai-jobs\] error job=jobs\.double .* error=ArgumentError message=zero/)
    end

    it "does not fail an already-succeeded job or mask job errors when the logger raises" do
      failing_logger = Object.new
      failing_logger.define_singleton_method(:info) { |*_args, **_kwargs| raise IOError, "disk full" }
      failing_logger.define_singleton_method(:error) { |*_args, **_kwargs| raise IOError, "disk full" }
      logging = Mankai::Jobs::Middleware::Logging.new(logger: failing_logger)
      runner = runner_for({"jobs.double" => job}, middleware: [logging])

      expect(runner.call(envelope("jobs.double", {"n" => 2}))).to have_attributes(status: :succeeded)
      failed = runner.call(envelope("jobs.double", {"n" => 0}))
      expect(failed.error.class_name).to eq("ArgumentError")
    end

    it "skips nil or empty locales on enqueue and perform in Middleware::Locale" do
      with_locale_calls = []
      i18n = Class.new do
        attr_accessor :locale

        def initialize(log)
          @locale = nil
          @log = log
        end

        def with_locale(loc)
          @log << loc
          yield
        end
      end.new(with_locale_calls)

      middleware = Mankai::Jobs::Middleware::Locale.new(i18n: i18n)
      env = envelope("jobs.double", {"n" => 2})
      enqueued = middleware.call(env)
      expect(enqueued.metadata).not_to have_key("locale")

      empty_env = env.with(metadata: {"locale" => ""})
      result = middleware.call(empty_env, job) { :ran }
      expect(result).to eq(:ran)
      expect(with_locale_calls).to be_empty
    end

    it "publishes perform, retry and fail events" do
      notifications = Dry::Monitor::Notifications.new(:test)
      events = []
      instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
      %i[perform retry fail].each { |name|
        notifications.subscribe(instrumenter.event_id(name)) { |event|
          events << [name, event[:envelope].job]
        }
      }

      runner = runner_for({"jobs.double" => job}, instrumenter: instrumenter)
      runner.call(envelope("jobs.double", {"n" => 2}))
      runner.call(envelope("jobs.double", {"n" => 0}))

      expect(events).to eq([[:perform, "jobs.double"], [:perform, "jobs.double"], [:fail, "jobs.double"]])
    end
  end

  describe "enqueueing" do
    let(:job) {
      Class.new(Mankai::Jobs::Job) {
        def call(**)
          Success()
        end
      }.new
    }
    let(:builder) { Mankai::Jobs::EnvelopeBuilder.new(registry: Mankai::Jobs::Registry::Map.new("jobs.x" => job), clock: clock) }

    it "rejects at: together with wait:" do
      expect(builder.call("jobs.x", {}, at: clock.now, wait: 1).failure.first).to eq(:invalid_options)
    end

    it "does not mutate a caller's Time" do
      local = Time.new(2026, 1, 1, 12, 0, 0, "+02:00")
      envelope = builder.call("jobs.x", {}, at: local).value!

      expect(local.utc_offset).to eq(7200)
      expect(envelope.scheduled_at).to eq(local)
      expect(envelope.scheduled_at.utc?).to be(true)
    end

    it "preserves large integers, unicode and nesting through JSON" do
      args = {"big" => 2**62, "text" => "naïve ✓", "deep" => {"list" => [1, [2, {"x" => nil}]]}}

      expect(Mankai::Jobs::Serializer.decode(Mankai::Jobs::Serializer.encode(args))).to eq(args)
    end

    it "gives each envelope its own id" do
      ids = Array.new(3) { builder.call("jobs.x").value!.id }

      expect(ids.uniq.size).to eq(3)
    end

    it "ignores scheduling on the inline backend and runs the job once" do
      runs = []
      job = Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| runs << 1 } }.new
      registry = Mankai::Jobs::Registry::Map.new("jobs.x" => job)
      enqueuer = Mankai::Jobs::Enqueuer.new(
        builder: Mankai::Jobs::EnvelopeBuilder.new(registry: registry),
        backend: Mankai::Jobs::Backends::Inline.new(runner: Mankai::Jobs::Runner.new(registry: registry))
      )

      enqueuer.call("jobs.x", {}, wait: 3600)
      expect(runs).to eq([1])
    end
  end

  describe Mankai::Jobs::ProviderSource do
    let(:job) {
      Class.new(Mankai::Jobs::Job) {
        def call(**)
          Failure(:no)
        end
      }.new
    }

    def container(&configure)
      job = self.job
      Class.new(Dry::System::Container) do
        register "jobs.no", job
        register "logger", Logger.new(StringIO.new)
        register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure(&configure)
        end
      end
    end

    it "accepts a backend object, a custom retry policy and recurring tasks" do
      backend = Mankai::Jobs::Backends::Memory.new(runner: nil)
      policy = ->(envelope:, error:, **) { Mankai::Jobs::Outcome.discarded(envelope, error) }
      c = container do |config|
        config.backend = backend
        config.retry_policy = policy
        config.log_jobs = false
        config.recurring = {"nightly" => {job: "jobs.no", schedule: "0 3 * * *"}}
      end
      c.start(:queue)

      expect(c["queue.backend"]).to equal(backend)
      expect(c["queue.runner"].retry_policy).to equal(policy)
      expect(c["queue.runner"].middleware.to_a).to be_empty
      expect(c["queue.runner"].call(envelope("jobs.no"))).to be_discarded
    end

    it "builds backends from registered factories with options" do
      c = container do |config|
        config.backend = :inline
        config.backend_options = {raise_on_failure: false}
      end
      c.start(:queue)

      expect(c["queue.enqueuer"].call("jobs.no")).to be_success
    end

    it "fails to start with invalid recurring tasks" do
      c = container { |config| config.recurring = {"bad" => {job: "jobs.no", schedule: "sometimes"}} }

      expect { c.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError, /bad/)
    end
  end
end
