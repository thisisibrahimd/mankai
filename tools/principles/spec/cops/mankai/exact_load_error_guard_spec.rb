# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::ExactLoadErrorGuard, :config do
  it "registers an offense for rescue LoadError without checking exception.path" do
    expect_offense(<<~RUBY)
      begin
        require "hanami"
      rescue LoadError
      ^^^^^^^^^^^^^^^^ Guard `rescue LoadError` by checking `exception.path` so transitive load errors are not swallowed (PRINCIPLES.md #12).
        nil
      end
    RUBY
  end

  it "allows rescue LoadError when exception.path is checked" do
    expect_no_offenses(<<~RUBY)
      begin
        require "hanami"
      rescue LoadError => exception
        raise unless exception.path == "hanami"
      end
    RUBY
  end
end
