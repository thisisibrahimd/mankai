# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::ErrorInheritance, :config do
  it "registers offenses for custom errors inheriting directly from StandardError" do
    expect_offense(<<~RUBY)
      class ConfigError < StandardError; end
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Custom error `ConfigError` must inherit from `<Gem>::Error` (or a subclass), not `StandardError` (PRINCIPLES.md #5).
      ParseError = Class.new(StandardError)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Custom error `ParseError` must inherit from `<Gem>::Error` (or a subclass), not `StandardError` (PRINCIPLES.md #5).
    RUBY
  end

  it "allows base Error < StandardError and subclasses of Error" do
    expect_no_offenses(<<~RUBY)
      class Error < StandardError; end
      class ConfigError < Error; end
      ParseError = Class.new(Error)
    RUBY
  end
end
