# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoBareRaise, :config do
  it "registers an offense for bare string raises and RuntimeError" do
    expect_offense(<<~RUBY)
      raise "boom"
      ^^^^^^^^^^^^ Raise a typed `<Gem>::Error` subclass instead of bare string or `RuntimeError` (PRINCIPLES.md #5).
      raise RuntimeError, "boom"
      ^^^^^^^^^^^^^^^^^^^^^^^^^^ Raise a typed `<Gem>::Error` subclass instead of bare string or `RuntimeError` (PRINCIPLES.md #5).
    RUBY
  end

  it "allows typed errors and bare re-raise" do
    expect_no_offenses(<<~RUBY)
      raise ConfigurationError, "bad config"
      raise ArgumentError, "invalid value"
      raise
    RUBY
  end
end
