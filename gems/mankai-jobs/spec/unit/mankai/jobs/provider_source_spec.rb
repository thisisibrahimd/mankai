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

  it "uses the documented defaults including memory backend, empty library_jobs, and job_ ULID ids" do
    job = greeter.new
    default_app = Class.new(Dry::System::Container) do
      register "jobs.greet", job
      register "logger", Logger.new(StringIO.new)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs)
    end
    default_app.start(:queue)

    provider_config = default_app.providers[:queue].source.config
    expect(provider_config.backend).to eq(:memory)
    expect(provider_config.backend_options).to eq({})
    expect(provider_config.jobs_namespace).to eq("jobs")
    expect(provider_config.middleware).to eq([])
    expect(provider_config.enqueue_middleware).to eq([])
    expect(provider_config.log_jobs).to be(true)
    expect(provider_config.retry_policy).to be_nil
    expect(provider_config.error_reporter).to be_nil
    expect(provider_config.serializers).to eq([])
    expect(provider_config.queue_prefix).to be_nil
    expect(provider_config.capture_locale).to be(false)
    expect(provider_config.recurring).to eq({})
    expect(provider_config.registry).to be_nil
    expect(provider_config.library_jobs).to eq({})
    expect(provider_config.logger_key).to eq("logger")
    expect(provider_config.notifications_key).to eq("notifications")
    expect(provider_config.i18n_key).to eq("i18n")
    expect(provider_config.id_generator).to respond_to(:call)
    expect(provider_config.clock).to respond_to(:call)

    expect(default_app["queue.backend"]).to be_a(Mankai::Jobs::Backends::Memory)
    envelope = default_app["queue.enqueuer"].call("jobs.greet", {name: "ada"}).value!
    expect(envelope.id).to match(/\Ajob_[0-9a-hjkmnp-tv-z]{26}\z/)
  end

  it "registers every job event once started, so they can be subscribed to before they fire" do
    require "dry/monitor"
    notifications = Dry::Monitor::Notifications.new(:test)
    container.register("notifications", notifications)
    container.start(:queue)

    %w[enqueue enqueue_many perform retry snooze discard fail hung].each do |name|
      expect { notifications.subscribe(:"mankai.jobs.#{name}") { nil } }.not_to raise_error
    end
  end

  it "lets the provider subscribe to job events in an after(:start) callback" do
    require "dry/monitor"
    failures = []
    job = Class.new(Mankai::Jobs::Job) {
      def call(**) = Failure(:nope)
    }.new
    app = Class.new(Dry::System::Container) do
      register "jobs.fail", job
      register "logger", Logger.new(StringIO.new)
      register "notifications", Dry::Monitor::Notifications.new(:test)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure { |config| config.backend = :memory }

        after(:start) do
          target["notifications"].subscribe(:"mankai.jobs.fail") { |event| failures << event[:envelope].job }
        end
      end
    end
    app.start(:queue)

    app["queue.enqueuer"].call("jobs.fail")
    app["queue.backend"].drain

    expect(failures).to eq(["jobs.fail"])
  end

  it "never resolves framework components as jobs" do
    container.start(:queue)

    expect(container["queue.enqueuer"].call("queue.enqueuer").failure.first).to eq(:unknown_job)
  end

  it "registers every job event during prepare before start" do
    require "dry/monitor"
    notifications = Dry::Monitor::Notifications.new(:test)
    container.register("notifications", notifications)
    container.prepare(:queue)

    %w[enqueue enqueue_many perform retry snooze discard fail hung].each do |name|
      expect { notifications.subscribe(:"mankai.jobs.#{name}") { nil } }.not_to raise_error
    end
  end

  it "spawns zero threads when starting with the :async backend" do
    job = greeter.new
    app = Class.new(Dry::System::Container) do
      register "jobs.greet", job
      register "logger", Logger.new(StringIO.new)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure { |config| config.backend = :async }
      end
    end

    before_threads = Thread.list.size
    app.start(:queue)
    expect(Thread.list.size).to eq(before_threads)
    app.stop(:queue)
  end

  it "returns UnknownJobError for unloaded slices (partial HANAMI_SLICES loading)" do
    loaded_slice = Class.new(Dry::System::Container)
    loaded_slice.register("jobs.ping", greeter.new)
    slices = Class.new do
      def initialize(map) = @map = map
      def [](name) = @map.fetch(name)
    end.new(billing: loaded_slice)
    fake_app = Struct.new(:slices).new(slices)
    registry = Mankai::Jobs::Registry::Slices.new(fake_app)

    expect(registry.fetch("billing:jobs.ping")).to be_a(greeter)
    expect { registry.fetch("admin:jobs.import") }.to raise_error(Mankai::Jobs::UnknownJobError, /no slice "admin"/)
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

  it "registers notifications when registered after prepare and supports retrying start" do
    require "dry/monitor"
    job = greeter.new
    app = Class.new(Dry::System::Container) do
      register "jobs.greet", job
      register "logger", Logger.new(StringIO.new)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure { |config| config.backend = :memory }
      end
    end

    app.prepare(:queue)
    bus = Dry::Monitor::Notifications.new(:test)
    app.register("notifications", bus)

    source = app.providers[:queue].source
    source.config.middleware = "invalid"
    expect { source.start }.to raise_error(Mankai::Jobs::ConfigurationError, /middleware/)

    source.config.middleware = []
    app.start(:queue)

    expect { bus.subscribe(:"mankai.jobs.enqueue") { nil } }.not_to raise_error
    app.stop(:queue)
    expect { app.stop(:queue) }.not_to raise_error
  end

  it "validates provider settings and wraps invalid built-in backend_options as ConfigurationError" do
    bad_configs = [
      ->(c) { c.backend_options = "bad" },
      ->(c) { c.middleware = "bad" },
      ->(c) { c.enqueue_middleware = "bad" },
      ->(c) { c.serializers = "bad" },
      ->(c) { c.middleware = [:not_callable] },
      ->(c) { c.enqueue_middleware = [:not_callable] },
      ->(c) { c.serializers = [:not_a_serializer] },
      ->(c) { c.registry = :not_a_registry },
      ->(c) { c.log_jobs = "yes" },
      ->(c) { c.capture_locale = "yes" },
      ->(c) { c.queue_prefix = "" },
      ->(c) { c.queue_prefix = "   " },
      ->(c) { c.queue_prefix = "bad\x00prefix" },
      ->(c) { c.clock = :not_callable },
      ->(c) { c.retry_policy = :not_callable },
      ->(c) { c.error_reporter = :not_callable },
      ->(c) { c.logger_key = "bad\x00key" },
      ->(c) { c.logger_key = "   " },
      ->(c) { c.notifications_key = 123 },
      ->(c) { c.i18n_key = "..." },
      ->(c) { c.jobs_namespace = "jobs\x00bad" },
      ->(c) { c.jobs_namespace = "   " },
      ->(c) { c.capture_locale = true },
      ->(c) { c.backend = :memory; c.backend_options = {unknown_opt: 1} },
      ->(c) { c.backend = :async; c.backend_options = {unknown_opt: 1} }
    ]

    bad_configs.each do |mutate|
      job = greeter.new
      app = Class.new(Dry::System::Container) do
        register "jobs.greet", job
        register "logger", Logger.new(StringIO.new)

        register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure(&mutate)
        end
      end

      expect { app.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError)
    end
  end
end
