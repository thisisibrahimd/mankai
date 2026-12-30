# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::HanamiReloadingConfig, :config do
  it "registers an offense for config.code_reloading" do
    expect_offense(<<~RUBY)
      enabled = app.config.code_reloading
                ^^^^^^^^^^^^^^^^^^^^^^^^^ Use `config.reloading.enabled` instead of `code_reloading` for Hanami 3.1 (PRINCIPLES.md #10).
    RUBY
  end

  it "allows config.reloading.enabled" do
    expect_no_offenses(<<~RUBY)
      enabled = app.config.reloading.enabled
    RUBY
  end
end
