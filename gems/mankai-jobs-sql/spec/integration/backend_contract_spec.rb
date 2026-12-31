# frozen_string_literal: true

require "mankai/jobs/testing/backend_examples"

RSpec.describe Mankai::Jobs::SQL::Backend do
  it_behaves_like "a mankai-jobs backend" do
    let(:backend_factory) do
      lambda do |runner:, clock:|
        store = Mankai::Jobs::SQL::Store.new(db: DB, clock: clock)
        described_class.new(
          store: store,
          runner: runner,
          builder: Mankai::Jobs::EnvelopeBuilder.new(registry: runner.registry, clock: clock),
          logger: null_logger,
          clock: clock,
          options: Mankai::Jobs::SQL::Options.call(
            heartbeat_interval: 1,
            shutdown_timeout: 1,
            workers: [{queues: ["*"], threads: 1, polling_interval: 0.02}],
            dispatchers: [{polling_interval: 0.02}]
          )
        )
      end
    end

    let(:drain_backend) do
      lambda do |backend|
        supervisor = backend.supervisor(mode: :async)
        thread = Thread.new { supervisor.run }
        begin
          eventually(timeout: 5) do
            counts = backend.counts
            counts[:ready].zero? && counts[:claimed].zero? && counts[:scheduled].zero?
          end
        ensure
          supervisor.stop
          thread.join(5)
        end
      end
    end
  end
end
