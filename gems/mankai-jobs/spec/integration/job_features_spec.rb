# frozen_string_literal: true

require "dry/operation"
require "dry/monitor"
require "dry/logger"
require "mankai/jobs/testing"

RSpec.describe "job features" do
  let(:clock) { FakeClock.new }

  def stack(jobs, serializers: [], queue_prefix: nil, enqueue_middleware: [], middleware: [], error_reporter: nil,
            notifications: nil)
    registry = Mankai::Jobs::Registry::Map.new(jobs)
    serializer = Mankai::Jobs::Serializer.new(serializers)
    instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
    runner = Mankai::Jobs::Runner.new(
      registry: registry, retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock, random: Random.new(1)),
      serializer: serializer, middleware: middleware, error_reporter: error_reporter, instrumenter: instrumenter, clock: clock
    )
    builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock, serializer: serializer,
      queue_prefix: queue_prefix)
    backend = Mankai::Jobs::Backends::Memory.new(runner: runner, clock: clock)
    enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend, middleware: enqueue_middleware,
      instrumenter: instrumenter)
    Struct.new(:runner, :builder, :backend, :enqueuer, keyword_init: true).new(runner: runner, builder: builder,
      backend: backend, enqueuer: enqueuer)
  end

  describe "retry_on and discard_on" do
    let(:timeout_error) {
      Class.new(StandardError) {
        def self.name
          "FakeTimeout"
        end
      }
    }

    let(:job_class) do
      timeout = timeout_error
      Class.new(Mankai::Jobs::Job) do
        config.jitter = 0
        retry_on timeout, attempts: 3, wait: 10
        retry_on :rate_limited, attempts: :unlimited, wait: ->(attempt, error) { attempt * 100 }, jitter: 0
        retry_on "KeyError", attempts: 2, wait: :exponential, report: true
        discard_on ArgumentError, :gone

        define_method(:call) do |mode:|
          case mode
          when "timeout" then raise timeout, "slow"
          when "limited" then Failure([:rate_limited, 30])
          when "key" then {}.fetch(:x)
          when "argument" then raise ArgumentError, "bad"
          when "gone" then Failure(:gone)
          when "other" then raise "boom"
          end
        end
      end
    end

    let(:reported) { [] }
    let(:s) {
      stack({"jobs.x" => job_class.new}, error_reporter: ->(error, context) {
        reported << [error.class.name, context[:status]]
      })
    }

    def run(mode)
      s.enqueuer.call("jobs.x", {mode: mode})
      outcomes = []
      10.times do
        drained = s.backend.drain(now: clock.now + 1_000_000)
        break if drained.empty?

        outcomes.concat(drained)
      end
      outcomes
    end

    it "retries a matching error up to the rule's own attempts, then fails" do
      outcomes = run("timeout")

      expect(outcomes.map(&:status)).to eq(%i[retry retry failed])
      expect(outcomes.first.retry_at).to eq(clock.now + 10)
      expect(outcomes.last.metadata).to eq("retries" => {"FakeTimeout" => 3})
    end

    it "matches returned failures by symbol, with a wait that sees the attempt and the error" do
      s.enqueuer.call("jobs.x", {mode: "limited"})
      first = s.backend.drain.first
      second = s.backend.drain(now: first.retry_at).first

      expect(first.retry_at).to eq(clock.now + 100)
      expect(second.retry_at).to eq(clock.now + 200)
      expect(second.metadata["retries"]).to eq(":rate_limited" => 2).or eq("rate_limited" => 2)
    end

    it "matches class names given as strings, and reports when asked" do
      expect(run("key").map(&:status)).to eq(%i[retry failed])
      expect(reported).to eq([["KeyError", :retry], ["KeyError", :failed]])
    end

    it "discards on matching errors and failures without reporting" do
      expect(run("argument").map(&:status)).to eq([:discarded])
      expect(run("gone").map(&:status)).to eq([:discarded])
      expect(reported).to be_empty
    end

    it "reports a returned Failure as a JobFailedError" do
      errors = []
      failing = Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| Failure(:nope) } }
      s = stack({"jobs.f" => failing.new}, error_reporter: ->(error, _context) { errors << error })
      s.enqueuer.call("jobs.f", {})
      s.backend.drain

      expect(errors.size).to eq(1)
      expect(errors.first).to be_a(Mankai::Jobs::JobFailedError)
      expect(errors.first.outcome.error.message).to eq(":nope")
    end

    it "falls back to max_attempts for unmatched errors, and reports the final failure" do
      expect(run("other").map(&:status)).to eq([:failed])
      expect(reported).to eq([["RuntimeError", :failed]])
    end

    # Runs a job with max_attempts 2 and a timeout rule of 3 attempts, raising per `modes` in turn.
    def run_modes(*modes)
      timeout = timeout_error
      mixed = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 2
        retry_on timeout, attempts: 3, wait: 1

        define_method(:call) { |**| modes.shift == "timeout" ? raise(timeout, "slow") : raise("boom") }
      end
      s = stack({"jobs.m" => mixed.new})
      s.enqueuer.call("jobs.m", {})
      5.times.flat_map { s.backend.drain(now: clock.now + 1_000_000) }
    end

    it "gives unmatched errors all of max_attempts, however many retries rules used" do
      expect(run_modes("timeout", "timeout", "other", "other").map(&:status)).to eq(%i[retry retry retry failed])
    end

    it "keeps a rule's attempts separate from max_attempts" do
      outcomes = run_modes("other", "timeout", "timeout", "timeout")

      expect(outcomes.map(&:status)).to eq(%i[retry retry retry failed])
      expect(outcomes.last.metadata).to eq("retries" => {"FakeTimeout" => 3})
    end

    describe "rule order" do
      def first_status(job_class)
        s = stack({"jobs.o" => job_class.new})
        s.enqueuer.call("jobs.o", {})
        s.backend.drain.first.status
      end

      def failing_job(parent = Mankai::Jobs::Job, &rules)
        Class.new(parent) do
          class_exec(&rules)
          define_method(:call) { |**| raise ArgumentError, "bad" }
        end
      end

      it "applies the first declared rule that matches, whatever its kind" do
        retry_first = failing_job {
          retry_on ArgumentError, wait: 1
          discard_on ArgumentError
        }
        discard_first = failing_job {
          discard_on ArgumentError
          retry_on ArgumentError, wait: 1
        }

        expect(first_status(retry_first)).to eq(:retry)
        expect(first_status(discard_first)).to eq(:discarded)
      end

      it "checks a subclass's rules before its parent's, so a subclass can narrow them" do
        parent = failing_job { retry_on StandardError, wait: 1 }
        child = failing_job(parent) { discard_on ArgumentError }

        expect(first_status(child)).to eq(:discarded)
        expect(first_status(parent)).to eq(:retry)
      end

      it "orders rules from the subclass up, each class's rules as declared" do
        parent = Class.new(Mankai::Jobs::Job) { discard_on :parent }
        child = Class.new(parent) {
          discard_on :child_first
          discard_on :child_second
        }
        grandchild = Class.new(child) { discard_on :grandchild }

        expect(grandchild.error_rules.map(&:key)).to eq(%w[grandchild child_first child_second parent])
      end
    end

    it "inherits rules and lets subclasses add their own" do
      child = Class.new(job_class) { discard_on :child_only }

      expect(child.error_rules.map(&:key)).to eq(["child_only"] + job_class.error_rules.map(&:key))
      expect(job_class.error_rules.map(&:key)).not_to include("child_only")
    end

    it "rejects invalid declarations" do
      expect { Class.new(Mankai::Jobs::Job) { retry_on } }.to raise_error(ArgumentError)
      expect { Class.new(Mankai::Jobs::Job) { retry_on StandardError, attempts: 0 } }.to raise_error(ArgumentError)
      expect { Class.new(Mankai::Jobs::Job) { retry_on StandardError, wait: :fibonacci } }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect { Class.new(Mankai::Jobs::Job) { discard_on 42 } }.to raise_error(ArgumentError)
    end
  end

  describe "after_discard" do
    it "runs when a job is discarded or fails for good, but not on retries" do
      calls = []
      job = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 2
        config.jitter = 0
        after_discard { |envelope, error| calls << [envelope.args["mode"], error.class.name] }
        after_discard :also

        define_method(:also) { |envelope, _error| calls << [:method, envelope.args["mode"]] }
        define_method(:call) { |mode:| mode == "discard" ? discard(:no) : raise("boom") }
      end.new
      s = stack({"jobs.x" => job})

      s.enqueuer.call("jobs.x", {mode: "discard"})
      s.enqueuer.call("jobs.x", {mode: "fail"})
      s.backend.drain
      expect(calls).to eq([["discard", "Mankai::Jobs::ErrorInfo"], [:method, "discard"]])

      s.backend.drain(now: clock.now + 1000)
      expect(calls.last(2)).to eq([%w[fail RuntimeError], [:method, "fail"]])
    end

    it "keeps the outcome when the hook itself raises" do
      job = Class.new(Mankai::Jobs::Job) do
        after_discard { |*| raise "hook broke" }
        def call(**)
          discard(:no)
        end
      end.new

      expect(stack({"jobs.x" => job}).runner.call(Mankai::Jobs::Envelope.new(id: "1", job: "jobs.x", args: {},
        queue: "q", priority: 0, scheduled_at: nil, attempts: 0, enqueued_at: clock.now, concurrency: nil))).to be_discarded
    end
  end

  describe "perform callbacks" do
    let(:log) { [] }

    let(:job_class) do
      log = self.log
      Class.new(Mankai::Jobs::Job) do
        before { |envelope| log << [:before, envelope.args["n"]] }

        before :guard
        around { |_envelope, run|
          log << :around_in
          run.call.tap { log << :around_out }
        }

        around :timed
        after { |_envelope, result| log << [:after, result] }

        define_method(:guard) { |envelope| envelope.args["n"].negative? ? Failure(:negative) : nil }
        define_method(:timed) { |_envelope, &block|
          log << :timed_in
          block.call.tap { log << :timed_out }
        }
        define_method(:call) { |n:|
          log << :call
          Success(n)
        }
      end
    end

    it "runs before, around and after callbacks in order" do
      s = stack({"jobs.x" => job_class.new})
      s.enqueuer.call("jobs.x", {n: 1})
      s.backend.drain

      expect(log).to eq([[:before, 1], :around_in, :timed_in, :call, :timed_out, :around_out, [:after, Dry::Monads::Success(1)]])
    end

    it "stops the job when a before callback returns a Failure" do
      s = stack({"jobs.x" => job_class.new})
      s.enqueuer.call("jobs.x", {n: -1})
      outcome = s.backend.drain.first

      expect(outcome).to be_failed
      expect(outcome.error.message).to eq(":negative")
      expect(log).to eq([[:before, -1]])
    end
  end

  describe "enqueue callbacks, middleware and events" do
    it "lets callbacks and middleware change or cancel an enqueue" do
      log = []
      job = Class.new(Mankai::Jobs::Job) do
        before_enqueue { |envelope|
          envelope.args["n"] == 13 ? Failure(:unlucky) : envelope.with(metadata: envelope.metadata.merge("tag" => "a"))
        }
        after_enqueue { |envelope| log << [:after, envelope.metadata] }
        def call(**)
          nil
        end
      end.new
      stamp = ->(envelope) { envelope.with(metadata: envelope.metadata.merge("stamp" => 1)) }
      block = ->(envelope) { envelope.args["n"] == 7 ? Dry::Monads::Failure(:blocked) : Dry::Monads::Success(envelope) }
      s = stack({"jobs.x" => job}, enqueue_middleware: [stamp, block])

      expect(s.enqueuer.call("jobs.x", {n: 1}).value!.metadata).to eq("tag" => "a", "stamp" => 1)
      expect(s.enqueuer.call("jobs.x", {n: 13}).failure).to eq([:cancelled, :unlucky])
      expect(s.enqueuer.call("jobs.x", {n: 7}).failure).to eq([:cancelled, :blocked])
      expect(s.enqueuer.call_many([["jobs.x", {n: 2}], ["jobs.x", {n: 13}]]).failure).to eq([:cancelled, :unlucky])
      expect(s.backend.enqueued.size).to eq(1)
      expect(log).to eq([[:after, {"tag" => "a", "stamp" => 1}]])
    end

    it "publishes enqueue events" do
      notifications = Dry::Monitor::Notifications.new(:test)
      events = []
      instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
      notifications.subscribe(instrumenter.event_id(:enqueue)) { |event| events << [:enqueue, event[:envelope].job] }
      notifications.subscribe(instrumenter.event_id(:enqueue_many)) { |event|
        events << [:enqueue_many, event[:envelopes].size]
      }
      job = Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new
      s = stack({"jobs.x" => job}, notifications: notifications)

      s.enqueuer.call("jobs.x")
      s.enqueuer.call_many([["jobs.x"], ["jobs.x"]])
      expect(events).to eq([[:enqueue, "jobs.x"], [:enqueue_many, 2]])
    end
  end

  describe "queue and priority" do
    let(:job) do
      Class.new(Mankai::Jobs::Job) do
        config.queue = ->(args) { args[:vip] ? "fast" : "slow" }
        config.priority = ->(args) { args[:vip] ? 0 : 10 }
        def call(**)
          nil
        end
      end.new
    end

    it "can be computed from the arguments" do
      s = stack({"jobs.x" => job})

      expect(s.enqueuer.call("jobs.x", {vip: true}).value!).to have_attributes(queue: "fast", priority: 0)
      expect(s.enqueuer.call("jobs.x", {vip: false}).value!).to have_attributes(queue: "slow", priority: 10)
    end

    it "gets the configured prefix" do
      s = stack({"jobs.x" => job}, queue_prefix: "staging")

      expect(s.enqueuer.call("jobs.x", {vip: true}).value!.queue).to eq("staging_fast")
      expect(s.enqueuer.call("jobs.x", {}, queue: "other").value!.queue).to eq("staging_other")
    end
  end

  describe "envelope: and reserved arguments" do
    it "passes the envelope to jobs that declare it, and reserves the name" do
      seen = []
      job = Class.new(Mankai::Jobs::Job) do
        define_method(:call) { |n:, envelope:| seen << [n, envelope.attempts, envelope.id.size] }
      end.new
      s = stack({"jobs.x" => job})

      s.enqueuer.call("jobs.x", {n: 1})
      s.backend.drain
      expect(seen).to eq([[1, 0, 30]])
      expect(s.enqueuer.call("jobs.x",
        {n: 1, envelope: "x"}).failure).to eq([:invalid_args, {envelope: ["is reserved"]}])
      expect(s.enqueuer.call("jobs.x", {"steps" => 1}).failure.first).to eq(:invalid_args)
      expect(s.enqueuer.call("jobs.x", {time_limit: 5}).failure).to eq([:invalid_args, {time_limit: ["is reserved"]}])
    end
  end

  describe "operations as jobs" do
    let(:operation) do
      Class.new(Dry::Operation) do
        include Mankai::Jobs::Performable

        config.queue = "ops"
        contract { required(:n).filled(:integer) }
        discard_on :negative

        def call(n:)
          positive = step(n.negative? ? Failure(:negative) : Success(n))
          step Success(positive * 2)
        end
      end
    end

    it "enqueues and runs a dry-operation that includes Performable" do
      s = stack({"jobs.double" => operation.new})

      expect(s.enqueuer.call("jobs.double", {n: 2}).value!.queue).to eq("ops")
      s.enqueuer.call("jobs.double", {n: -1})
      expect(s.backend.drain.map {
        [_1.status, _1.value]
      }).to eq([[:succeeded, Dry::Monads::Success(4)], [:discarded, nil]])
    end
  end

  describe "resumable steps" do
    let(:progress) { [] }

    let(:job_class) do
      progress = self.progress
      Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 3
        config.jitter = 0

        define_method(:call) do |items:, steps:, fail_at: nil|
          steps.step(:prepare) { progress << :prepare }
          steps.step(:process, start: 0) do |step|
            (step.cursor...items).each do |i|
              raise "failed at #{i}" if i == fail_at && !progress.include?([:failed, i])

              progress << i
              step.advance!(i + 1)
            end
          end
          steps.step(:finish) { progress << :finish }
          Success()
        end
      end
    end

    it "runs every step once when nothing interrupts it" do
      s = stack({"jobs.x" => job_class.new})
      s.enqueuer.call("jobs.x", {items: 3})

      expect(s.backend.drain.map(&:status)).to eq([:succeeded])
      expect(progress).to eq([:prepare, 0, 1, 2, :finish])
    end

    it "pauses at a checkpoint when interrupted and resumes from the cursor without using an attempt" do
      s = stack({"jobs.x" => job_class.new})
      envelope = s.enqueuer.call("jobs.x", {items: 5}).value!
      calls = 0
      interrupted = -> { (calls += 1) > 3 } # stop after a few checkpoints

      outcome = s.runner.call(envelope, interrupted: interrupted)
      expect(outcome).to have_attributes(status: :retry, retry_reason: :interrupted, counts_attempt?: false, retry_at: clock.now)
      expect(outcome.metadata["steps"]).to eq("completed" => ["prepare"], "current" => "process", "cursor" => 2)

      resumed = Mankai::Jobs::Backend.retried(envelope, outcome)
      expect(resumed.attempts).to eq(0)
      expect(s.runner.call(resumed)).to be_succeeded
      expect(progress).to eq([:prepare, 0, 1, 2, 3, 4, :finish])
    end

    it "keeps progress when retried after an error" do
      progress = self.progress
      s = stack({"jobs.x" => job_class.new})
      s.enqueuer.call("jobs.x", {items: 4, fail_at: 2})

      first = s.backend.drain.first
      expect(first).to have_attributes(status: :retry)
      expect(first.metadata["steps"]["cursor"]).to eq(2)

      progress << [:failed, 2]
      expect(s.backend.drain(now: first.retry_at).map(&:status)).to eq([:succeeded])
      expect(progress).to eq([:prepare, 0, 1, [:failed, 2], 2, 3, :finish])
    end

    describe "with a timeout" do
      # Sleeps past its 50 ms timeout while processing item 1 on its first run.
      let(:slow_job) do
        progress = self.progress
        Class.new(Mankai::Jobs::Job) do
          config.timeout = 0.05
          retry_on Mankai::Jobs::JobTimeoutError, attempts: 2, wait: 1

          define_method(:call) do |items:, steps:|
            steps.step(:process, start: 0) do |step|
              (step.cursor...items).each do |i|
                sleep 0.06 if i == 1 && !progress.include?(1)
                progress << i
                step.advance!(i + 1)
              end
            end
            Success()
          end
        end
      end

      it "raises JobTimeoutError at the next checkpoint and resumes from the saved cursor" do
        s = stack({"jobs.x" => slow_job.new})
        s.enqueuer.call("jobs.x", {items: 4})

        first = s.backend.drain.first
        expect([first.status, first.error.class_name]).to eq([:retry, "Mankai::Jobs::JobTimeoutError"])
        expect(first.metadata["steps"]).to eq("completed" => [], "current" => "process", "cursor" => 2)

        expect(s.backend.drain(now: first.retry_at).map(&:status)).to eq([:succeeded])
        expect(progress).to eq([0, 1, 2, 3])
      end

      it "pauses instead when the worker is stopping" do
        s = stack({"jobs.x" => slow_job.new})
        envelope = s.enqueuer.call("jobs.x", {items: 4}).value!
        stopping = false
        interrupted = -> { stopping ||= progress.include?(1) }

        outcome = s.runner.call(envelope, interrupted: interrupted)
        expect(outcome).to have_attributes(status: :retry, retry_reason: :interrupted, counts_attempt?: false)
        expect(outcome.metadata["steps"]["cursor"]).to eq(2)
      end
    end
  end

  describe "serializers" do
    let(:job) do
      Class.new(Mankai::Jobs::Job) do
        define_method(:call) { |**args| Success(args) }
      end.new
    end

    it "round-trips opted-in types exactly" do
      s = stack({"jobs.x" => job}, serializers: Mankai::Jobs::Serializers::ALL)
      at = Time.new(2026, 1, 2, 3, 4, 5.123456789r, "+09:00")
      args = {at: at, on: Date.new(2026, 2, 3), price: BigDecimal("19.99"), kind: :daily, nested: [{when: at}]}

      envelope = s.enqueuer.call("jobs.x", args).value!
      expect(JSON.parse(JSON.generate(envelope.args))).to eq(envelope.args)
      value = s.backend.drain.first.value.value!

      # Top-level keys become keywords; nested hashes keep String keys (declare a contract to change that).
      expect(value).to eq(args.merge(nested: [{"when" => at}]))
      expect(value[:at].utc_offset).to eq(9 * 3600)
    end

    it "stays strict by default and rejects the reserved key" do
      s = stack({"jobs.x" => job})

      expect(s.enqueuer.call("jobs.x", {at: Time.now}).failure.first).to eq(:unserializable_args)
      expect(s.enqueuer.call("jobs.x", {"_mankai_jobs" => "x"}).failure.first).to eq(:unserializable_args)
    end

    it "fails jobs whose stored values need a serializer that is not configured" do
      writer = stack({"jobs.x" => job}, serializers: [Mankai::Jobs::Serializers::Symbol])
      envelope = writer.enqueuer.call("jobs.x", {kind: :daily}).value!

      expect(stack({"jobs.x" => job}).runner.call(envelope).error.message).to include('no serializer "symbol"')
    end

    it "fails with SerializationError when a stored tagged payload is malformed at perform time" do
      s = stack({"jobs.x" => job}, serializers: Mankai::Jobs::Serializers::ALL)
      envelope = Mankai::Jobs::Envelope.new(
        id: "bad-1", job: "jobs.x", args: {"at" => {"_mankai_jobs" => "time", "value" => "not-a-time"}},
        queue: "default", priority: 0, scheduled_at: nil, attempts: 0, enqueued_at: clock.now, concurrency: nil
      )

      outcome = s.runner.call(envelope)
      expect(outcome.status).to eq(:failed)
      expect(outcome.error.class_name).to eq("Mankai::Jobs::SerializationError")
    end

    it "round-trips Dry::Schema.JSON coercions end-to-end under the default strict serializer" do
      stripped_string = Dry::Types["strict.string"].constructor(&:strip)
      default_role = Dry::Types["strict.string"].default("member")
      received = []

      coercing = Class.new(Mankai::Jobs::Job) do
        contract do
          required(:on).filled(:date)
          required(:at).filled(:time)
          required(:dt).filled(:date_time)
          required(:amount).filled(:decimal)
          required(:kind).filled(:symbol)
          required(:flag).value(:bool)
          optional(:note).maybe(:string)
          required(:name).filled(stripped_string)
          optional(:role).filled(default_role)
          required(:meta).hash
          required(:dates).array(:date)
          required(:nested).hash do
            required(:due).filled(:date)
            optional(:label).filled(:string)
          end
          required(:items).array(:hash) do
            required(:price).filled(:decimal)
          end
        end

        define_method(:call) do |**args|
          received << args
          Success(args)
        end
      end.new

      s = stack({"jobs.x" => coercing})
      envelope = s.enqueuer.call(
        "jobs.x",
        {
          on: "2027-01-02",
          at: "2027-01-02T03:04:05Z",
          dt: "2027-01-02T03:04:05+02:00",
          amount: "19.99",
          kind: "daily",
          flag: false,
          note: nil,
          name: "  Ada  ",
          meta: {a: 1},
          dates: ["2027-04-05"],
          nested: {due: "2027-02-03", secret: "drop"},
          items: [{price: "1.50", unused: true}],
          extra: "drop"
        }
      ).value!

      expect(JSON.parse(JSON.generate(envelope.args))).to eq(envelope.args)
      expect(envelope.args).not_to have_key("extra")
      expect(envelope.args["nested"]).not_to have_key("secret")
      expect(envelope.args["items"].first).not_to have_key("unused")

      # Simulate a JSON storage round trip (as SQL backends do) before running.
      stored = envelope.with(args: JSON.parse(JSON.generate(envelope.args)))
      outcome = s.runner.call(stored)
      expect(outcome.status).to eq(:succeeded)
      expect(received.first).to eq(
        on: Date.new(2027, 1, 2),
        at: Time.utc(2027, 1, 2, 3, 4, 5),
        dt: DateTime.iso8601("2027-01-02T03:04:05+02:00"),
        amount: BigDecimal("19.99"),
        kind: :daily,
        flag: false,
        note: nil,
        name: "Ada",
        role: "member",
        meta: {"a" => 1},
        dates: [Date.new(2027, 4, 5)],
        nested: {due: Date.new(2027, 2, 3)},
        items: [{price: BigDecimal("1.50")}]
      )
      expect(s.enqueuer.call("jobs.x", {on: "not-a-date", amount: "abc"}).failure.first).to eq(:invalid_args)
    end

    it "round-trips Dry::Schema.JSON coercions when Serializers::ALL is configured" do
      received = []
      coercing = Class.new(Mankai::Jobs::Job) do
        contract do
          required(:on).filled(:date)
          required(:at).filled(:time)
          required(:dt).filled(:date_time)
          required(:amount).filled(:decimal)
          required(:kind).filled(:symbol)
        end

        define_method(:call) do |**args|
          received << args
          Success()
        end
      end.new

      s = stack({"jobs.x" => coercing}, serializers: Mankai::Jobs::Serializers::ALL)
      envelope = s.enqueuer.call(
        "jobs.x",
        {
          on: Date.new(2027, 1, 2),
          at: Time.utc(2027, 1, 2, 3, 4, 5),
          dt: "2027-01-02T03:04:05+02:00",
          amount: BigDecimal("19.99"),
          kind: :daily,
          extra: "drop"
        }
      ).value!

      expect(JSON.parse(JSON.generate(envelope.args))).to eq(envelope.args)
      expect(envelope.args["on"]).to eq("_mankai_jobs" => "date", "value" => "2027-01-02")
      expect(envelope.args["dt"]).to eq("2027-01-02T03:04:05+02:00")
      expect(envelope.args).not_to have_key("extra")

      s.backend.drain
      expect(received.first).to eq(
        on: Date.new(2027, 1, 2),
        at: Time.utc(2027, 1, 2, 3, 4, 5),
        dt: DateTime.iso8601("2027-01-02T03:04:05+02:00"),
        amount: BigDecimal("19.99"),
        kind: :daily
      )
    end

    it "supports duck-typed custom contracts and rejects reserved keys they introduce" do
      result_struct = Struct.new(:success?, :failure?, :errors, :to_h)
      custom_contract = lambda do |input|
        result_struct.new(true, false, {}, {on: Date.iso8601(input.fetch("on"))})
      end
      received = []
      custom_job = Class.new(Mankai::Jobs::Job) do
        define_singleton_method(:contract) { custom_contract }
        define_method(:call) do |**args|
          received << args
          Success()
        end
      end.new

      s = stack({"jobs.x" => custom_job})
      envelope = s.enqueuer.call("jobs.x", {on: "2027-05-06", extra: "drop"}).value!
      expect(envelope.args).to eq("on" => "2027-05-06")
      expect(s.backend.drain.first.status).to eq(:succeeded)
      expect(received).to eq([{on: Date.new(2027, 5, 6)}])

      reserved_contract = ->(_input) { result_struct.new(true, false, {}, {"_mankai_jobs" => "evil"}) }
      bad_job = Class.new(Mankai::Jobs::Job) do
        define_singleton_method(:contract) { reserved_contract }
        def call(**)
          Success()
        end
      end.new
      expect(stack({"jobs.bad" => bad_job}).enqueuer.call("jobs.bad", {}).failure.first).to eq(:unserializable_args)
    end
  end

  describe "logging" do
    it "logs structured, tagged lines with Hanami's logger" do
      io = StringIO.new
      logger = Dry.Logger(:test, stream: io, template: "%<tags>s %<message>s %<payload>s")
      job = Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new
      s = stack({"jobs.x" => job}, middleware: [Mankai::Jobs::Middleware::Logging.new(logger: logger)])

      s.enqueuer.call("jobs.x", {})
      s.backend.drain
      expect(io.string).to include("mankai-jobs").and include("start").and include("job=\"jobs.x\"").and include("duration_ms=")
    end
  end

  describe Mankai::Jobs::Middleware::Locale do
    it "captures the locale at enqueue and restores it while the job runs" do
      i18n = Class.new do
        attr_accessor :locale

        def initialize
          @locale = :en
        end

        def with_locale(locale)
          previous, @locale = @locale, locale
          yield
        ensure
          @locale = previous
        end
      end.new
      seen = []
      job = Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| seen << i18n.locale } }.new
      locale = described_class.new(i18n: i18n)
      s = stack({"jobs.x" => job}, middleware: [locale], enqueue_middleware: [locale])

      i18n.locale = :de
      expect(s.enqueuer.call("jobs.x").value!.metadata).to eq("locale" => "de")
      i18n.locale = :en
      s.backend.drain
      expect(seen).to eq([:de])
      expect(i18n.locale).to eq(:en)
    end
  end

  describe Mankai::Jobs::MailerJob do
    let(:deliveries) { [] }

    let(:mailers) do
      deliveries = self.deliveries
      result = Struct.new(:success?, :error)
      ok = Object.new.tap { |m|
        m.define_singleton_method(:deliver) { |**input|
          deliveries << input
          result.new(true, nil)
        }
      }
      bad = Object.new.tap { |m| m.define_singleton_method(:deliver) { |**| result.new(false, "smtp down") } }
      {"mailers.welcome" => ok, "mailers.broken" => bad, "repos.users" => ok}
    end

    let(:s) { stack({"jobs.deliver_mail" => described_class.new(mailers: mailers)}) }

    it "delivers a mailer later with its input" do
      s.enqueuer.call("jobs.deliver_mail", {mailer: "mailers.welcome", input: {name: "Ada"}})

      expect(s.backend.drain.map(&:status)).to eq([:succeeded])
      expect(deliveries).to eq([{name: "Ada"}])
    end

    it "only reaches mailers, and retries failed deliveries" do
      s.enqueuer.call("jobs.deliver_mail", {mailer: "repos.users"})
      s.enqueuer.call("jobs.deliver_mail", {mailer: "mailers.broken"})

      outcomes = s.backend.drain
      expect(outcomes.map(&:status)).to eq(%i[failed retry])
      expect(outcomes.first.error.message).to include("unknown_mailer")
      expect(deliveries).to be_empty
    end

    it "needs to know where the mailers are" do
      expect { described_class.new }.to raise_error(ArgumentError, /mailers:/)
    end
  end

  describe "test helpers" do
    include Mankai::Jobs::Testing

    let(:job) {
      Class.new(Mankai::Jobs::Job) {
        def call(**)
          nil
        end
      }.new
    }
    let(:s) { stack({"jobs.x" => job, "jobs.y" => job}) }

    def jobs_backend
      s.backend
    end

    it "matches only what a block enqueued, with time and priority" do
      s.enqueuer.call("jobs.x", {n: 0})

      expect { s.enqueuer.call("jobs.x", {n: 1}, wait: 60, priority: 3) }
        .to enqueue_job("jobs.x").with(n: 1).at(clock.now + 60).with_priority(3).once
      expect { s.enqueuer.call("jobs.y") }.not_to enqueue_job("jobs.x")
      expect { s.enqueuer.call("jobs.x", {n: 2}, wait: 30) }.to enqueue_job("jobs.x").at(clock.now..clock.now + 60)
      expect { 2.times { s.enqueuer.call("jobs.y") } }.to enqueue_job.twice
    end

    it "runs only the jobs enqueued inside perform_enqueued_jobs" do
      s.enqueuer.call("jobs.x", {n: 0})

      outcomes = perform_enqueued_jobs { s.enqueuer.call("jobs.y", {n: 1}) }
      expect(outcomes.map { _1.envelope.job }).to eq(["jobs.y"])
      expect(jobs_backend.enqueued.map(&:job)).to eq(["jobs.x"])
    end

    it "provides Minitest-style assertions" do
      host = Class.new do
        include Mankai::Jobs::Testing::Assertions

        attr_reader :failures, :backend

        def initialize(backend)
          (@backend = backend) && (@failures = [])
        end

        def jobs_backend
          backend
        end

        def assert(ok, message)
          ok || failures << message
        end

        def assert_equal(expected, actual, message)
          expected == actual || failures << message
        end
      end.new(s.backend)

      host.assert_enqueued_jobs(2, "jobs.x") { 2.times { s.enqueuer.call("jobs.x", {n: 1}) } }
      host.assert_enqueued_job("jobs.x", {n: 1}, count: 2)
      host.assert_no_enqueued_jobs { nil }
      expect(host.failures).to be_empty

      host.assert_enqueued_job("jobs.y")
      expect(host.failures.first).to include("Expected jobs.y to be enqueued")
    end
  end

  describe Mankai::Jobs::Backends::Async do
    it "runs jobs on threads, including scheduled jobs and retries" do
      ran = Queue.new
      job = Class.new(Mankai::Jobs::Job) do
        config.max_attempts = 2
        config.backoff = 0.05
        config.jitter = 0
        define_method(:call) do |n:, envelope:|
          ran << [n, envelope.attempts]
          raise "first try" if n == 3 && envelope.attempts.zero?
        end
      end.new
      registry = Mankai::Jobs::Registry::Map.new("jobs.x" => job)
      backend = described_class.new(runner: Mankai::Jobs::Runner.new(registry: registry), threads: 2)
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: Mankai::Jobs::EnvelopeBuilder.new(registry: registry),
        backend: backend)

      enqueuer.call("jobs.x", {n: 1})
      enqueuer.call("jobs.x", {n: 2}, wait: 0.1)
      enqueuer.call("jobs.x", {n: 3})
      expect(backend.wait_until_idle(timeout: 5)).to be(true)
      backend.close

      expect(Array.new(ran.size) { ran.pop }).to contain_exactly([1, 0], [2, 0], [3, 0], [3, 1])
      expect {
        backend.push(enqueuer.builder.call("jobs.x", {n: 4}).value!)
      }.to raise_error(Mankai::Jobs::Error, /closed/)
    end

    it "reports a run that hangs, and lets it finish" do
      release = Queue.new
      job = Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| Success(release.pop) } }.new
      registry = Mankai::Jobs::Registry::Map.new("jobs.x" => job)
      notifications = Dry::Monitor::Notifications.new(:test)
      instrumenter = Mankai::Jobs::Instrumenter.new(notifications)
      hung = Queue.new
      notifications.subscribe(:"mankai.jobs.hung") { |event| hung << event.payload }
      runner = Mankai::Jobs::Runner.new(registry: registry, instrumenter: instrumenter)
      backend = described_class.new(runner: runner, threads: 1, hung_after: 0.1, hung_grace: 1)
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: Mankai::Jobs::EnvelopeBuilder.new(registry: registry),
        backend: backend)

      enqueuer.call("jobs.x", {})
      payload = hung.pop(timeout: 5)
      expect(payload).to include(envelope: an_object_having_attributes(job: "jobs.x"), time_limit: nil)
      expect(payload[:running_for]).to be >= 0.1

      release << :done
      expect(backend.wait_until_idle(timeout: 5)).to be(true)
      backend.close
      expect(hung).to be_empty
    end
  end
end
