# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoWallClockDuration, :config do
  it "registers an offense for Time.now elapsed duration math" do
    expect_offense(<<~RUBY)
      elapsed = Time.now - started_at
                ^^^^^^^^^^^^^^^^^^^^^ Avoid `Time.now` for duration math; use `Process.clock_gettime(Process::CLOCK_MONOTONIC)` (PRINCIPLES.md #3).
    RUBY
  end

  it "allows monotonic clock math and numeric cutoff subtraction" do
    expect_no_offenses(<<~RUBY)
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      cutoff = Time.now.utc - Integer(older_than)
      yesterday = Time.now.utc - 86_400
    RUBY
  end
end
