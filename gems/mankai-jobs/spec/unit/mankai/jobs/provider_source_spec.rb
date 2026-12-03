# frozen_string_literal: true

require "dry/system"
require "mankai/jobs/testing"

RSpec.describe Mankai::Jobs::ProviderSource do
  let(:greeter) do
    Class.new(Mankai::Jobs::Job) do
      def call(name:)
        Success("hi #{name}")
      end
    end
  end

  let(:container) do
    job = greeter.new
    Class.new(Dry::System::Container) do
      register "jobs.greet", job
      register "logger", Logger.new(StringIO.new)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure { |config| config.backend = :memory }
      end
    end
  end

  it "registers the enqueuer, backend and friends under the provider's namespace" do
    container.start(:queue)

    expect(container.keys).to include("queue.enqueuer", "queue.backend", "queue.runner", "queue.builder",
      "queue.registry")
    expect(container["queue.enqueuer"].call("jobs.greet", {name: "ada"})).to be_success

    backend = container["queue.backend"]
    expect(backend).to be_a(Mankai::Jobs::Backends::Memory)
    expect(backend.drain.map(&:value)).to eq([Dry::Monads::Success("hi ada")])
  end

  it "never resolves framework components as jobs" do
    container.start(:queue)

    expect(container["queue.enqueuer"].call("queue.enqueuer").failure.first).to eq(:unknown_job)
  end

  describe Mankai::Jobs::Testing do
    include Mankai::Jobs::Testing

    it "matches enqueued jobs" do
      container.start(:queue)
      backend = container["queue.backend"]
      container["queue.enqueuer"].call("jobs.greet", {name: "ada"}, queue: "low")

      expect(backend).to have_enqueued_job("jobs.greet").with(name: "ada").on_queue(:low).once
      expect(backend).not_to have_enqueued_job("jobs.greet").with(name: "bob")
    end
  end
end
