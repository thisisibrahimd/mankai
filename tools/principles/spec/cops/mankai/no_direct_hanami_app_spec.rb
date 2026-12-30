# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoDirectHanamiApp, :config do
  it "registers an offense for Hanami.app[...]" do
    expect_offense(<<~RUBY)
      Hanami.app["logger"]
      ^^^^^^^^^^^^^^^^^^^^ Avoid `Hanami.app[...]` service-locator lookups; inject dependencies via `initialize` or `Deps` (PRINCIPLES.md #2).
    RUBY
  end

  it "allows injected dependencies" do
    expect_no_offenses(<<~RUBY)
      container["logger"]
    RUBY
  end
end
