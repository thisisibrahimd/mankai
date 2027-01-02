# frozen_string_literal: true

require "dry/system"

RSpec.describe "library jobs" do
  let(:task_job_class) do
    Class.new(Mankai::Jobs::Job) do
      def call(step:)
        Success("ran:#{step}")
      end
    end
  end

  let(:app_job_class) do
    Class.new(Mankai::Jobs::Job) do
      def call(**)
        Success(:app_ok)
      end
    end
  end

  def build_container(library_jobs: {}, jobs_namespace: "jobs", &extra)
    Class.new(Dry::System::Container) do
      register "logger", Logger.new(StringIO.new)
      class_eval(&extra) if extra

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure do |config|
          config.backend = :memory
          config.jobs_namespace = jobs_namespace
          config.library_jobs = library_jobs
        end
      end
    end
  end

  it "enqueues and performs a mapped library job" do
    task_job = task_job_class.new
    container = build_container(library_jobs: {"mankai.workflows.task" => "workflows.jobs.task"}) do
      register "workflows.jobs.task", task_job
    end
    container.start(:queue)

    result = container["queue.enqueuer"].call("mankai.workflows.task", {step: "start"})
    expect(result).to be_success
    expect(result.value!.job).to eq("mankai.workflows.task")
    expect(container["queue.backend"].drain.map(&:value)).to eq([Dry::Monads::Success("ran:start")])
  end

  it "copies and freezes library_jobs without mutating the caller's hash" do
    caller_map = {"mankai.workflows.task" => "workflows.jobs.task"}
    task_job = task_job_class.new
    container = build_container(library_jobs: caller_map) do
      register "workflows.jobs.task", task_job
      register "workflows.jobs.other", task_job
    end
    container.start(:queue)

    expect(caller_map).not_to be_frozen
    caller_map["mankai.workflows.other"] = "workflows.jobs.other"
    expect(container["queue.enqueuer"].call("mankai.workflows.other").failure.first).to eq(:unknown_job)
  end

  it "fails with unknown_job for an unmapped reserved mankai.* key" do
    container = build_container(library_jobs: {"mankai.workflows.task" => "workflows.jobs.task"})
    container.start(:queue)

    result = container["queue.enqueuer"].call("mankai.unknown.task")
    expect(result).to be_failure
    expect(result.failure.first).to eq(:unknown_job)
    expect { container["queue.registry"].fetch("mankai.unknown.task") }
      .to raise_error(Mankai::Jobs::UnknownJobError)
  end

  it "keeps strict resolution for keys outside jobs_namespace and non-jobs" do
    task_job = task_job_class.new
    container = build_container(library_jobs: {"mankai.workflows.task" => "workflows.jobs.task"}) do
      register "workflows.jobs.task", task_job
      register "repos.user_repo", Object.new
      register "jobs.helper", Object.new
    end
    container.start(:queue)

    expect(container["queue.enqueuer"].call("repos.user_repo").failure.first).to eq(:unknown_job)
    expect(container["queue.enqueuer"].call("jobs.helper").failure.first).to eq(:unknown_job)
    expect(container["queue.enqueuer"].call("mankai.workflows.task", {step: "ok"})).to be_success

    registry = container["queue.registry"]
    expect(registry.key?("mankai.workflows.task")).to be(true)
    expect(registry.key?("mankai.unknown.task")).to be(false)
    expect(registry.key?("repos.user_repo")).to be(false)
    expect(registry.key?("jobs.helper")).to be(false)
  end

  it "raises ConfigurationError at boot for invalid library_jobs before registering components" do
    [
      "not-a-hash",
      [[:a, :b]],
      {123 => "workflows.jobs.task"},
      {"mankai.workflows.task": "workflows.jobs.task"},
      {"" => "workflows.jobs.task"},
      {"mankai." => "workflows.jobs.task"},
      {"mankai.workflows.task" => ""},
      {"mankai.workflows.task" => :"workflows.jobs.task"},
      {"mankai.workflows.task" => 123},
      {"mankai.workflows.task" => nil}
    ].each do |invalid_map|
      container = build_container(library_jobs: invalid_map)

      expect { container.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect(container.keys).not_to include("queue.enqueuer", "queue.registry", "queue.builder")
    end
  end

  it "rejects library_jobs keys outside the reserved mankai. namespace at boot" do
    container = build_container(library_jobs: {"workflows.task" => "workflows.jobs.task"})

    expect { container.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError, /mankai\./)
    expect(container.keys).not_to include("queue.enqueuer")
  end

  it "rejects jobs_namespace equal to mankai or starting with mankai. at boot" do
    ["mankai", "mankai.custom", "", nil].each do |bad_namespace|
      container = build_container(jobs_namespace: bad_namespace)

      expect { container.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError)
      expect(container.keys).not_to include("queue.enqueuer")
    end
  end

  it "resolves library jobs lazily when another provider boots after queue" do
    task_job = task_job_class.new
    container = build_container(library_jobs: {"mankai.workflows.task" => "workflows.jobs.task"})
    container.start(:queue)

    container.register_provider(:workflows, namespace: true) do
      start { register "jobs.task", task_job }
    end

    result = container["queue.enqueuer"].call("mankai.workflows.task", {step: "late"})
    expect(result).to be_success
    expect(container["queue.backend"].drain.map(&:value)).to eq([Dry::Monads::Success("ran:late")])
  end

  it "resolves library jobs freshly on every perform after a reload" do
    version = 1
    dynamic_container = Class.new do
      define_method(:key?) { |key| key == "workflows.jobs.task" }
      define_method(:[]) do |key|
        raise KeyError, key unless key == "workflows.jobs.task"

        current = version
        Class.new(Mankai::Jobs::Job) do
          define_method(:call) { |**| Success("v#{current}") }
        end.new
      end
    end.new

    inner = Mankai::Jobs::Registry::Container.new(dynamic_container)
    registry = Mankai::Jobs::Registry::Library.new(
      inner: inner, container: dynamic_container, map: {"mankai.workflows.task" => "workflows.jobs.task"}
    )
    builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry)
    runner = Mankai::Jobs::Runner.new(registry: registry)

    first_envelope = builder.call("mankai.workflows.task").value!
    expect(runner.call(first_envelope).value).to eq(Dry::Monads::Success("v1"))

    version = 2
    second_envelope = builder.call("mankai.workflows.task").value!
    expect(runner.call(second_envelope).value).to eq(Dry::Monads::Success("v2"))
  end

  it "rejects a library job mapped to a non-Performable component with :unknown_job" do
    container = build_container(library_jobs: {"mankai.workflows.task" => "workflows.not_a_job"}) do
      register "workflows.not_a_job", Object.new
    end
    container.start(:queue)

    result = container["queue.enqueuer"].call("mankai.workflows.task")
    expect(result).to be_failure
    expect(result.failure.first).to eq(:unknown_job)
    expect(result.failure.last).to include("not a job")
  end

  describe "slice-scoped providers and partial HANAMI_SLICES loading" do
    it "skips slice prefix for mankai.* keys, falls back to app container, and tolerates unloaded slices" do
      task_job = task_job_class.new
      admin_job = app_job_class.new
      library_map = {"mankai.workflows.task" => "workflows.jobs.task"}

      app_container = Class.new(Dry::System::Container) do
        register "logger", Logger.new(StringIO.new)
        register "workflows.jobs.task", task_job

        register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure do |config|
            config.backend = :memory
            config.library_jobs = library_map
          end
        end
      end

      admin_container = Class.new(Dry::System::Container) do
        register "logger", Logger.new(StringIO.new)
        register "jobs.import", admin_job
      end

      # Simulate HANAMI_SLICES=admin: only :admin is loaded, accessing :billing raises.
      fake_slices = Class.new do
        include Enumerable

        def initialize(map) = @map = map
        def each(&block) = @map.each_value(&block)
        def [](name) = @map.fetch(name)
      end

      fake_app = Struct.new(:container, :slices) do
        def app? = true
        def app = self
        def key?(key) = container.key?(key)
        def [](key) = container[key]
      end.new(app_container, nil)

      admin_slice = Struct.new(:container, :app, :slice_name) do
        def app? = false
        def key?(key) = container.key?(key)
        def [](key) = container[key]
      end.new(admin_container, fake_app, :admin)

      fake_app.slices = fake_slices.new(admin: admin_slice)
      fake_hanami = Module.new do
        define_singleton_method(:app?) { true }
        define_singleton_method(:app) { fake_app }
      end
      stub_const("Hanami", fake_hanami)

      app_container.start(:queue)
      shared_backend = app_container["queue.backend"]

      admin_container.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure do |config|
          config.backend = shared_backend
          config.library_jobs = library_map
        end
      end
      admin_container.start(:queue)

      # Library key skips the "admin:" slice prefix and resolves from the app container.
      library_result = admin_container["queue.enqueuer"].call("mankai.workflows.task", {step: "from_slice"})
      expect(library_result).to be_success
      expect(library_result.value!.job).to eq("mankai.workflows.task")

      # Regular slice job still gets the "admin:" prefix.
      slice_result = admin_container["queue.enqueuer"].call("jobs.import")
      expect(slice_result).to be_success
      expect(slice_result.value!.job).to eq("admin:jobs.import")

      # Unloaded slice under partial HANAMI_SLICES fails cleanly with :unknown_job.
      unloaded_result = admin_container["queue.enqueuer"].call("billing:jobs.charge")
      expect(unloaded_result).to be_failure
      expect(unloaded_result.failure.first).to eq(:unknown_job)

      # Both the library job and the slice job drain on the shared backend.
      expect(shared_backend.drain.map(&:value)).to eq([
        Dry::Monads::Success("ran:from_slice"),
        Dry::Monads::Success(:app_ok)
      ])
    end

    it "prefers a slice-local registration over the app fallback when both exist" do
      app_task = Class.new(Mankai::Jobs::Job) { def call(**) = Success(:from_app) }.new
      slice_task = Class.new(Mankai::Jobs::Job) { def call(**) = Success(:from_slice) }.new

      app_container = Class.new(Dry::System::Container) { register "workflows.jobs.task", app_task }
      slice_container = Class.new(Dry::System::Container) { register "workflows.jobs.task", slice_task }

      registry = Mankai::Jobs::Registry::Library.new(
        inner: Mankai::Jobs::Registry::Container.new(slice_container),
        container: slice_container,
        fallback_container: app_container,
        map: {"mankai.workflows.task" => "workflows.jobs.task"}
      )

      expect(registry.fetch("mankai.workflows.task").call).to eq(Dry::Monads::Success(:from_slice))
    end
  end
end
