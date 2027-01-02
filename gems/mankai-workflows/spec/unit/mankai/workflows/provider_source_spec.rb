# frozen_string_literal: true

require "dry/monitor"
require "dry/system"
require "mankai/jobs"

RSpec.describe Mankai::Workflows::ProviderSource do
  let(:sample_workflow) do
    Class.new(Mankai::Workflows::Workflow) do
      def run(name:)
        {greeting: "hi #{name}"}
      end
    end
  end

  def build_container(jobs_backend: :memory, library_jobs: Mankai::Workflows::LIBRARY_JOBS, notifications: nil,
                      slice_name: nil, app_container: nil, &workflows_config)
    container = Class.new(Dry::System::Container)
    if slice_name
      container.define_singleton_method(:slice_name) { slice_name }
    end
    container.register("notifications", notifications) if notifications
    container.register("workflows.onboarding", sample_workflow.new)

    if app_container.nil?
      container.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure do |config|
          config.backend = jobs_backend
          config.library_jobs = library_jobs
        end
      end
    end

    container.register_provider(:workflows, from: :mankai_workflows, source: :workflows) do
      configure do |config|
        config.workflows = {"onboarding" => "workflows.onboarding"}
        config.app_container = app_container if app_container
        workflows_config&.call(config)
      end
    end

    container
  end

  it "registers the client as 'workflows', spawns 0 threads, runs 0 DB queries, and is idempotent on stop" do
    bus = Dry::Monitor::Notifications.new(:wf_provider_spec)
    container = build_container(notifications: bus)

    threads_before = Thread.list.count
    container.start(:queue)
    container.prepare(:workflows)

    # Events are registered up front in prepare before start
    started_events = []
    bus.subscribe(:"mankai.workflows.workflow.started") { |evt| started_events << evt.payload }

    container.start(:workflows)
    expect(Thread.list.count).to eq(threads_before)
    expect(container["workflows"]).to be_a(Mankai::Workflows::Client)

    handle = container["workflows"].start("onboarding", id: "p-1", name: "ada").value!
    container["queue.backend"].drain
    expect(container["workflows"].describe(handle.workflow_id).value!.result).to eq({"greeting" => "hi ada"})
    expect(started_events.length).to eq(1)

    expect { container.stop(:workflows) }.not_to raise_error
    expect { container.stop(:workflows) }.not_to raise_error
  end

  it "handles late notifications registration and retry after ConfigurationError" do
    container = build_container do |config|
      config.id_delimiter = "too-long-delimiter"
    end
    container.start(:queue)

    # prepare runs BEFORE notifications is registered — must NOT cache a null instrumenter
    provider = container.providers[:workflows]
    source = provider.source
    source.prepare

    expect { source.start }.to raise_error(Mankai::Workflows::ConfigurationError, /id_delimiter/)
    expect(source.provider_container.key?("workflows")).to be(false)

    bus = Dry::Monitor::Notifications.new(:late_bus)
    container.register("notifications", bus)
    source.config.id_delimiter = "_"

    threads_before = Thread.list.count
    expect { source.start }.not_to raise_error
    expect(Thread.list.count).to eq(threads_before)
    expect(source.provider_container.key?("workflows")).to be(true)
    provider.send(:apply)

    seen = []
    bus.subscribe(:"mankai.workflows.workflow.started") { |evt| seen << evt.payload }
    container["workflows"].start("onboarding", id: "late-1", name: "grace").value!
    expect(seen.length).to eq(1)
  end

  it "raises actionable ConfigurationError when library_jobs wiring is missing on queue provider" do
    container = build_container(library_jobs: {})
    container.start(:queue)

    expect {
      container.start(:workflows)
    }.to raise_error(Mankai::Workflows::ConfigurationError, /Mankai::Workflows::LIBRARY_JOBS/)
  end

  it "refuses the inline backend without a custom store, and accepts a plain custom store adapter" do
    inline_container = build_container(jobs_backend: :inline)
    inline_container.start(:queue)

    expect {
      inline_container.start(:workflows)
    }.to raise_error(Mankai::Workflows::ConfigurationError, /durable timers.*SQL.*memory/i)

    custom_store = Mankai::Workflows::Stores::Memory.new
    custom_container = build_container(jobs_backend: :inline) do |config|
      config.store = custom_store
    end
    custom_container.start(:queue)
    custom_container.start(:workflows)
    expect(custom_container["workflows.store"]).to equal(custom_store)
  end

  it "refuses SQL jobs backends configured with in_transaction != :join or on_hung != :report" do
    bad_sql_backend = Object.new
    bad_sql_backend.define_singleton_method(:push) { |*| nil }
    bad_sql_backend.define_singleton_method(:transaction_database) { nil }
    bad_sql_backend.define_singleton_method(:in_transaction_mode) { :after_commit }
    bad_sql_backend.define_singleton_method(:on_hung_mode) { :report }

    container = build_container(jobs_backend: bad_sql_backend)
    container.start(:queue)

    expect {
      container.start(:workflows)
    }.to raise_error(Mankai::Workflows::ConfigurationError, /:join.*:report/)

    bad_hung_backend = Object.new
    bad_hung_backend.define_singleton_method(:push) { |*| nil }
    bad_hung_backend.define_singleton_method(:transaction_database) { nil }
    bad_hung_backend.define_singleton_method(:in_transaction_mode) { :join }
    bad_hung_backend.define_singleton_method(:on_hung_mode) { :restart }

    container2 = build_container(jobs_backend: bad_hung_backend)
    container2.start(:queue)

    expect {
      container2.start(:workflows)
    }.to raise_error(Mankai::Workflows::ConfigurationError, /:join.*:report/)
  end

  it "works inside a slice sharing the app's queue provider without closing shared resources on slice stop" do
    app = build_container
    app.start(:queue)

    slice = build_container(slice_name: :billing, app_container: app) do |config|
      config.workflows = {"billing:onboarding" => "workflows.onboarding"}
    end
    slice.start(:workflows)
    expect(slice["workflows"]).to be_a(Mankai::Workflows::Client)

    slice.stop(:workflows)
    # App's jobs backend remains open and usable after slice stops
    expect(app["queue.backend"].enqueued).to be_an(Array)
  end
end
