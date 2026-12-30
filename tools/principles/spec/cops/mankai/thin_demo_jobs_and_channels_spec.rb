# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::ThinDemoJobsAndChannels, :config do
  it "registers an offense when injecting a repo into a job or channel" do
    expect_offense(<<~RUBY)
      class RecordGreeting < DemoApp::Job
        include Deps["repos.greeting_repo"]
                     ^^^^^^^^^^^^^^^^^^^^^ Inject an operation instead of `repos.greeting_repo` in jobs and channels (PRINCIPLES.md #6).
      end
    RUBY
  end

  it "allows injecting operations" do
    expect_no_offenses(<<~RUBY)
      class RecordGreeting < DemoApp::Job
        include Deps["operations.record_greeting"]
      end
    RUBY
  end
end
