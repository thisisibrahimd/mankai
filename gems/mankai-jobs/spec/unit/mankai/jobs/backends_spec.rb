# frozen_string_literal: true

require "tmpdir"
require "mankai/jobs/testing/backend_examples"

RSpec.describe "built-in backends" do
  let(:clock) { FakeClock.new }
  let(:performed) { [] }

  let(:job_class) do
    log = performed
    Class.new(Mankai::Jobs::Job) do
      config.max_attempts = 2
      config.backoff = 30
      config.jitter = 0
      define_method(:call) do |n:|
        log << n
        n.odd? ? Failure(:odd) : Success()
      end
    end
  end

  let(:registry) { Mankai::Jobs::Registry::Map.new("jobs.count" => job_class.new) }
  let(:runner) { Mankai::Jobs::Runner.new(registry: registry, retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock)) }
  let(:builder) { Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock) }

  describe Mankai::Jobs::Backends::Memory do
    let(:backend) { described_class.new(runner: runner, clock: clock) }
    let(:enqueuer) { Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend) }

    it_behaves_like "a mankai-jobs backend" do
      let(:backend_factory) { ->(runner:, clock:) { described_class.new(runner: runner, clock: clock) } }
    end

    it "holds jobs until drained, runs due jobs, and requeues retries" do
      enqueuer.call("jobs.count", {n: 2})
      enqueuer.call("jobs.count", {n: 3})
      enqueuer.call("jobs.count", {n: 4}, wait: 60)
      expect(performed).to be_empty

      expect(backend.drain.map(&:status)).to eq(%i[succeeded retry])
      expect(performed).to eq([2, 3])
      expect(backend.enqueued.map { _1.args["n"] }).to contain_exactly(3, 4)

      clock.advance(60)
      expect(backend.drain.map(&:status)).to contain_exactly(:failed, :succeeded)
      expect(backend.enqueued).to be_empty
    end

    it "returns a defensive copy from #outcomes" do
      enqueuer.call("jobs.count", {n: 2})
      backend.drain

      copy = backend.outcomes
      copy.clear
      expect(backend.outcomes.size).to eq(1)
    end
  end

  describe Mankai::Jobs::Backends::Inline do
    it_behaves_like "a mankai-jobs backend", retries: false, scheduling: false do
      let(:backend_factory) { ->(runner:, clock:) { described_class.new(runner: runner, clock: clock) } }
    end

    it "runs jobs on push and raises when they do not succeed" do
      enqueuer = Mankai::Jobs::Enqueuer.new(builder: builder, backend: described_class.new(runner: runner))

      expect(enqueuer.call("jobs.count", {n: 2})).to be_success
      result = enqueuer.call("jobs.count", {n: 1})
      expect(result.failure.last).to be_a(Mankai::Jobs::JobFailedError)
      expect(performed).to eq([2, 1])
    end

    it "only logs failures when raise_on_failure is false" do
      io = StringIO.new
      enqueuer = Mankai::Jobs::Enqueuer.new(
        builder: builder,
        backend: described_class.new(runner: runner, logger: Logger.new(io), raise_on_failure: false)
      )
      expect(enqueuer.call("jobs.count", {n: 1})).to be_success
      expect(io.string).to include("[mankai-jobs] inline job failed job=jobs.count")
    end
  end

  describe Mankai::Jobs::Backends::Async do
    it_behaves_like "a mankai-jobs backend" do
      let(:backend_factory) { ->(runner:, clock:) { described_class.new(runner: runner, clock: clock, threads: 2) } }
    end

    it "does not spawn threads during initialize (lazy start on first push)" do
      before_threads = Thread.list.size
      backend = described_class.new(runner: runner, clock: clock, threads: 2)
      expect(Thread.list.size).to eq(before_threads)
      backend.close
      expect(Thread.list.size).to eq(before_threads)
    end

    it "raises Mankai::Jobs::Error (never ClosedQueueError) when pushing after or during close" do
      backend = described_class.new(runner: runner, clock: clock, threads: 2)
      envelope = builder.call("jobs.count", {n: 2}).value!
      backend.push(envelope)
      backend.wait_until_idle(timeout: 5)
      backend.close

      expect { backend.push(builder.call("jobs.count", {n: 4}).value!) }
        .to raise_error(Mankai::Jobs::Error, /closed/)
    end

    it "restarts worker threads cleanly in a forked child process" do
      skip "fork unavailable" unless Process.respond_to?(:fork)

      reader, writer = IO.pipe
      parent_results = []
      job = Class.new(Mankai::Jobs::Job) do
        define_method(:call) do |pid_file:|
          File.write(pid_file, Process.pid.to_s)
          parent_results << Process.pid
          Success()
        end
      end
      fork_registry = Mankai::Jobs::Registry::Map.new("jobs.mark" => job.new)
      fork_runner = Mankai::Jobs::Runner.new(registry: fork_registry)
      fork_builder = Mankai::Jobs::EnvelopeBuilder.new(registry: fork_registry)
      backend = described_class.new(runner: fork_runner, threads: 1)

      Dir.mktmpdir do |dir|
        parent_file = File.join(dir, "parent.pid")
        child_file = File.join(dir, "child.pid")
        backend.push(fork_builder.call("jobs.mark", {pid_file: parent_file}).value!)
        expect(backend.wait_until_idle(timeout: 5)).to be(true)

        pid = Process.fork do
          reader.close
          backend.push(fork_builder.call("jobs.mark", {pid_file: child_file}).value!)
          ok = backend.wait_until_idle(timeout: 5)
          backend.close
          writer.write(ok ? "ok" : "timeout")
          writer.close
          exit!(0)
        end
        writer.close
        status = reader.read
        reader.close
        Process.wait(pid)
        backend.close

        expect(status).to eq("ok")
        expect(File.read(child_file)).to eq(pid.to_s)
      end
    end
  end
end
