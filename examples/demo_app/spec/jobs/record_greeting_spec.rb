# frozen_string_literal: true

require "mankai/jobs/testing"

RSpec.describe DemoApp::Jobs::RecordGreeting, :db do
  include Mankai::Jobs::Testing

  let(:enqueuer) { Hanami.app["queue.enqueuer"] }
  let(:greetings) { Hanami.app["repos.greeting_repo"] }

  before { jobs_backend.clear }

  it "is enqueued to the memory backend in tests and runs when drained" do
    expect(enqueuer.call("jobs.record_greeting", {name: "Ada"})).to be_success
    expect(jobs_backend).to have_enqueued_job("jobs.record_greeting").with(name: "Ada").on_queue("mailers").once
    expect(greetings.all).to be_empty

    expect(jobs_backend.drain.map(&:status)).to eq([:succeeded])
    expect(greetings.all.map(&:message)).to eq(["Hello, Ada!"])
  end

  it "discards blank names" do
    enqueuer.call("jobs.record_greeting", {name: " "})

    expect(jobs_backend.drain.map(&:status)).to eq([:discarded])
  end

  it "rejects arguments that break its contract" do
    expect(enqueuer.call("jobs.record_greeting",
      {name: 1}).failure).to eq([:invalid_args, {name: ["must be a string"]}])
  end
end
