# frozen_string_literal: true

require "logger"
require "stringio"

module SQLSpecHelpers
  class FakeClock
    attr_accessor :now

    def initialize(now = Time.utc(2026, 1, 1, 12, 0, 0))
      @now = now
    end

    def call
      @now
    end

    def advance(seconds)
      @now += seconds
    end
  end

  def null_logger
    Logger.new(StringIO.new)
  end

  def tables
    Mankai::Jobs::SQL::Tables.new
  end

  # Builds a full stack around a Map registry of jobs: builder, runner, store, backend, enqueuer.
  # `runner_options` go to the Runner, such as instrumenter: or error_reporter:.
  def build_stack(jobs, clock: FakeClock.new, runner_options: {}, **store_options)
    registry = Mankai::Jobs::Registry::Map.new(jobs)
    builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
    runner = Mankai::Jobs::Runner.new(registry: registry, retry_policy: Mankai::Jobs::RetryPolicy.new(clock: clock),
      clock: clock, **runner_options)
    rescuer = ->(envelope, error) { runner.recover(envelope, error) }
    store = Mankai::Jobs::SQL::Store.new(db: DB, clock: clock, rescuer: rescuer, **store_options)
    backend = Mankai::Jobs::SQL::Backend.new(store: store, runner: runner, builder: builder, logger: null_logger,
      clock: clock)
    Struct.new(:clock, :builder, :runner, :store, :backend, :enqueuer, keyword_init: true).new(
      clock: clock, builder: builder, runner: runner, store: store, backend: backend,
      enqueuer: Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)
    )
  end

  # Claims and runs everything ready, like one pass of a worker, without threads.
  def work_off(stack, queues: ["*"], process_id: nil, limit: 100)
    process_id ||= stack.store.processes.register(kind: :worker, name: "test-#{rand(1 << 30)}", pid: Process.pid,
      hostname: "test")
    stack.store.claim(queues, limit, process_id).map do |record|
      outcome = stack.runner.call(record.to_envelope)
      stack.store.finish(record, outcome)
      outcome
    end
  end

  def count(name)
    DB[tables[name]].count
  end

  # Polls until the block is truthy or the timeout passes.
  def eventually(timeout: 10)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      result = yield
      return result if result
      raise "condition not met within #{timeout}s" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
  end
end
