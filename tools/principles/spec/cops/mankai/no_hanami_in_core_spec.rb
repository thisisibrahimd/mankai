# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoHanamiInCore, :config do
  it "registers an offense when referencing Hanami in core library code" do
    expect_offense(<<~RUBY)
      Hanami.logger.info("hello")
      ^^^^^^ Do not reference `Hanami` in core gem code; isolate Hanami integration in dedicated optional files (PRINCIPLES.md #12).
    RUBY
  end

  it "allows defined?(Hanami) guards" do
    expect_no_offenses(<<~RUBY)
      defined?(Hanami)
    RUBY
  end
end
