# Test workflows and replay histories

`mankai-workflows` ships an in-memory test environment with virtual time skipping, activity
stubbing, and replay matchers so workflow specs run in milliseconds with zero real `sleep` calls.

## Use `Testing::Environment`

```ruby
require "mankai/workflows/testing"

RSpec.describe MyApp::Workflows::Onboarding do
  include Mankai::Workflows::Testing::Matchers

  let(:env) do
    Mankai::Workflows::Testing::Environment.new(
      workflows: {"onboarding" => described_class},
      activities: {
        "activities.send_welcome_email" => MyApp::Activities::SendWelcomeEmail.new
      }
    )
  end

  it "sends a reminder after 24 hours without verification" do
    env.stub_activity("activities.send_welcome_email", {"sent_to" => "ada@example.com"})

    handle = env.start("onboarding", id: "u-1", name: "Ada", email: "ada@example.com").value!
    expect(env.describe(handle.workflow_id).value!.status).to eq("waiting")

    env.advance_time(86_401)
    expect(env.describe(handle.workflow_id).value!.result).to eq({"status" => "timed_out"})
  end
end
```

## Verify replay compatibility

Export a real history with `hanami workflows export WORKFLOW_ID > spec/fixtures/onboarding.json`
and verify that code edits stay replay-compatible:

```ruby
it "replays production histories without non-determinism errors" do
  json = File.read("spec/fixtures/onboarding.json")
  expect(json).to be_replayable_by(MyApp::Workflows::Onboarding)
end
```

In Minitest, include `Mankai::Workflows::Testing::Matchers` and call
`assert_replayable_by(MyApp::Workflows::Onboarding, json)`.

## Test custom store adapters

If you build a custom store adapter, run the shared contract suite against it:

```ruby
# RSpec
require "mankai/workflows/testing/store_examples"

RSpec.describe MyCustomStore do
  it_behaves_like "a mankai-workflows store" do
    subject(:store) { described_class.new }
  end
end
```
