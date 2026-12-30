# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoKernelWarn, :config do
  it "registers offenses for bare warn and Kernel.warn" do
    expect_offense(<<~RUBY)
      warn "something failed"
      ^^^^^^^^^^^^^^^^^^^^^^^ Use an injected logger instead of `Kernel#warn` (PRINCIPLES.md #13).
      Kernel.warn("something failed")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use an injected logger instead of `Kernel#warn` (PRINCIPLES.md #13).
    RUBY
  end

  it "allows logger.warn" do
    expect_no_offenses(<<~RUBY)
      @logger.warn("something failed", reason: :timeout)
    RUBY
  end
end
