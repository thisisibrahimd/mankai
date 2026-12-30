# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoSleepInUnitSpecs, :config do
  it "registers offenses for sleep and Kernel.sleep" do
    expect_offense(<<~RUBY)
      sleep 0.1
      ^^^^^^^^^ Avoid `sleep` in unit specs; inject a fake clock or synchronization primitive (PRINCIPLES.md #16).
      Kernel.sleep(1)
      ^^^^^^^^^^^^^^^ Avoid `sleep` in unit specs; inject a fake clock or synchronization primitive (PRINCIPLES.md #16).
    RUBY
  end

  it "allows fake clock advances" do
    expect_no_offenses(<<~RUBY)
      clock.advance(5)
    RUBY
  end
end
