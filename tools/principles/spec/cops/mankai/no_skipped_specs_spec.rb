# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoSkippedSpecs, :config do
  it "registers offenses for xit and xdescribe" do
    expect_offense(<<~RUBY)
      xdescribe "skipped" do
      ^^^^^^^^^^^^^^^^^^^ Do not commit `xdescribe` skipped specs; fix, remove, or use a documented `skip` (PRINCIPLES.md #16).
        xit "does something" do
        ^^^^^^^^^^^^^^^^^^^^ Do not commit `xit` skipped specs; fix, remove, or use a documented `skip` (PRINCIPLES.md #16).
        end
      end
    RUBY
  end

  it "allows normal specs and explicit conditional skip" do
    expect_no_offenses(<<~RUBY)
      describe "active" do
        it "runs" do
          skip "requires Postgres" unless pg?
        end
      end
    RUBY
  end
end
