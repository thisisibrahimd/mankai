# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe DemoApp::Workflows::Onboarding, :db do
  include Mankai::Workflows::Testing::Matchers

  let(:env) do
    Mankai::Workflows::Testing::Environment.new(
      workflows: {"onboarding" => described_class},
      activities: {
        "activities.record_welcome_greeting" => Hanami.app["activities.record_welcome_greeting"],
        "activities.send_welcome_email" => Hanami.app["activities.send_welcome_email"]
      }
    )
  end

  let(:delivery_method) { Hanami.app["mailers.delivery_method"] }
  let(:greetings) { Hanami.app["repos.greeting_repo"] }

  before { delivery_method.clear }

  it "completes when email_verified signal arrives and replays deterministically" do
    handle = env.start("onboarding", id: "user-1", name: "Ada", email: "ada@demo.test", reminder_after: 3600).value!
    expect(env.describe(handle.workflow_id).value!.status).to eq("waiting")
    expect(env.query(handle.workflow_id, :stage).value!).to eq("awaiting_verification")
    expect(delivery_method.deliveries.length).to eq(1)

    env.signal(handle.workflow_id, :email_verified, {by: "link"}).value!
    desc = env.describe(handle.workflow_id).value!
    expect(desc.status).to eq("completed")
    expect(desc.result).to eq({
      "status" => "verified",
      "greeting" => "Hello, Ada!",
      "verified_by" => "link"
    })
    expect(greetings.all.map(&:message)).to eq(["Hello, Ada!"])
    expect(env.history(handle.workflow_id).value!).to be_replayable_by(described_class)
  end

  it "sends a reminder when verification times out using virtual time skipping" do
    handle = env.start("onboarding", id: "user-2", name: "Grace", email: "grace@demo.test", reminder_after: 600).value!
    expect(env.describe(handle.workflow_id).value!.status).to eq("waiting")

    env.advance_time(601)
    desc = env.describe(handle.workflow_id).value!
    expect(desc.status).to eq("completed")
    expect(desc.result).to eq({
      "status" => "reminded",
      "greeting" => "Hello, Grace!",
      "reminder" => "Hello, Grace (reminder)!"
    })
  end

  it "cancels cleanly while awaiting verification" do
    handle = env.start("onboarding", id: "user-3", name: "Lin", email: "lin@demo.test").value!
    env.cancel(handle.workflow_id, reason: "user deleted account").value!

    desc = env.describe(handle.workflow_id).value!
    expect(desc.status).to eq("cancelled")
    expect(desc.close_reason).to eq("cancelled")
  end

  it "wires into Hanami.app['workflows'] and runs through the app's jobs backend" do
    Hanami.app["queue.backend"].clear
    client = Hanami.app["workflows"]

    handle = client.start("onboarding", id: "app-user-1", name: "Ada", email: "ada@demo.test").value!
    Hanami.app["queue.backend"].drain
    expect(client.describe(handle.workflow_id).value!.status).to eq("waiting")

    client.signal(handle.workflow_id, :email_verified, {by: "web"}).value!
    Hanami.app["queue.backend"].drain
    expect(client.describe(handle.workflow_id).value!.status).to eq("completed")
  end
end
