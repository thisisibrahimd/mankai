# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoEnvInProviders, :config do
  it "registers an offense for ENV access inside providers" do
    expect_offense(<<~RUBY)
      url = ENV.fetch("DATABASE_URL")
            ^^^ Read configuration from `settings` instead of `ENV` inside providers (PRINCIPLES.md #8).
    RUBY
  end

  it "allows reading from settings" do
    expect_no_offenses(<<~RUBY)
      url = target["settings"].database_url
    RUBY
  end
end
