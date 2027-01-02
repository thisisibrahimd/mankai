# frozen_string_literal: true

require "mankai/workflows/sql"
require "mankai/workflows/testing"

RSpec.describe DemoApp::Workflows::WelcomeCampaign, :db do
  include Mankai::Workflows::Testing::Matchers

  let(:env) do
    Mankai::Workflows::Testing::Environment.new(
      workflows: {
        "welcome_campaign" => described_class,
        "audit_greeting" => Hanami.app["workflows.audit_greeting"]
      },
      activities: {
        "activities.record_welcome_greeting" => Hanami.app["activities.record_welcome_greeting"],
        "activities.record_locale_greeting" => Hanami.app["activities.record_locale_greeting"]
      }
    )
  end

  let(:greetings) { Hanami.app["repos.greeting_repo"] }

  it "fans out to two thin Dry::Operation activities, accepts an update, runs a child workflow, and replays" do
    handle = env.start("welcome_campaign", id: "camp-1", name: "Ada").value!
    expect(env.describe(handle.workflow_id).value!.status).to eq("waiting")

    rejected = env.update(handle.workflow_id, :set_reviewer, data: {reviewer: "   "})
    expect(rejected).to eq(Dry::Monads::Failure[:rejected, "reviewer cannot be blank"])

    reply = env.update(handle.workflow_id, :set_reviewer, data: {reviewer: "Grace"}, wait: 5)
    expect(reply).to eq(Dry::Monads::Success({"reviewer" => "Grace"}))

    env.signal(handle.workflow_id, :finalize).value!
    desc = env.describe(handle.workflow_id).value!
    expect(desc.status).to eq("completed")
    expect(desc.result).to eq({
      "primary" => "Hello, Ada!",
      "localized" => "Hello, Ada (i18n)!",
      "reviewer" => "Grace",
      "audit" => "Hello, Ada (reviewed by Grace)!"
    })
    expect(greetings.all.map(&:message)).to contain_exactly(
      "Hello, Ada!",
      "Hello, Ada (i18n)!",
      "Hello, Ada (reviewed by Grace)!"
    )
    expect(env.history(handle.workflow_id).value!).to be_replayable_by(described_class)
  end

  it "runs end-to-end on PostgreSQL with search_attributes and survives a mid-run worker restart" do
    db = Hanami.app["db.gateway"].connection
    store = Mankai::Workflows::SQL::Store.new(db: db)
    queue = []
    dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
      enqueuer: lambda do |job_key, args, **|
        queue << [job_key.to_s, args]
        Dry::Monads::Success(true)
      end
    )
    registry = Mankai::Workflows::Registry.new(
      workflows: {
        "welcome_campaign" => "workflows.welcome_campaign",
        "audit_greeting" => "workflows.audit_greeting"
      },
      container: Hanami.app
    )
    search_decls = {"campaign" => :string}
    drain = lambda do |executor|
      until queue.empty?
        job_key, args = queue.shift
        if job_key == "mankai.workflows.task"
          executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
        elsif job_key == "mankai.workflows.activity_task"
          executor.execute_activity_attempt(
            workflow_id: args[:workflow_id], run_id: args[:run_id],
            seq: args[:seq], attempt: args[:attempt], input: args[:input] || {}
          )
        end
      end
    end

    # Worker 1 starts the workflow and completes the initial fan-out activities
    executor_one = Mankai::Workflows::Engine::Executor.new(
      store: store, registry: registry, dispatcher: dispatcher, search_attributes: search_decls
    )
    client_one = Mankai::Workflows::Client.new(executor: executor_one)
    wf_id = "pg-camp-#{Process.pid}"
    client_one.start(
      "welcome_campaign",
      id: wf_id,
      name: "Ada",
      search_attributes: {"campaign" => "spring"}
    ).value!
    drain.call(executor_one)
    expect(client_one.describe(wf_id).value!.status).to eq("waiting")

    # Simulate a worker restart with a brand new Executor and Client against the same PostgreSQL tables
    executor_two = Mankai::Workflows::Engine::Executor.new(
      store: store, registry: registry, dispatcher: dispatcher, search_attributes: search_decls
    )
    client_two = Mankai::Workflows::Client.new(executor: executor_two)

    pending = client_two.update(wf_id, :set_reviewer, data: {reviewer: "Grace"}, wait: 0)
    expect(pending).to be_failure
    tag, update_id = pending.failure
    expect(tag).to eq(:pending)
    drain.call(executor_two)
    expect(client_two.fetch_update(update_id)).to eq(Dry::Monads::Success({"reviewer" => "Grace"}))

    client_two.signal(wf_id, :finalize).value!
    drain.call(executor_two)

    desc = client_two.describe(wf_id).value!
    expect(desc.status).to eq("completed")
    expect(desc.result).to eq({
      "primary" => "Hello, Ada!",
      "localized" => "Hello, Ada (i18n)!",
      "reviewer" => "Grace",
      "audit" => "Hello, Ada (reviewed by Grace)!"
    })
    listed = client_two.list(where: {"campaign" => "spring"}).value!
    expect(listed.items.map(&:workflow_id)).to include(wf_id)
  end

  it "wires into Hanami.app['workflows'] with search_attributes" do
    Hanami.app["queue.backend"].clear
    client = Hanami.app["workflows"]

    handle = client.start(
      "welcome_campaign",
      id: "app-camp-1",
      name: "Ada",
      search_attributes: {"campaign" => "launch"}
    ).value!
    Hanami.app["queue.backend"].drain
    expect(client.describe(handle.workflow_id).value!.status).to eq("waiting")

    client.signal(handle.workflow_id, :finalize).value!
    Hanami.app["queue.backend"].drain
    expect(client.describe(handle.workflow_id).value!.status).to eq("completed")
    expect(client.list(where: {"campaign" => "launch"}).value!.items.map(&:workflow_id)).to include("app-camp-1")
  end
end
