# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoSequelLit, :config do
  it "registers an offense for Sequel.lit" do
    expect_offense(<<~RUBY)
      ds.where(Sequel.lit("queue = '\#{queue}'"))
               ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid `Sequel.lit`; use Sequel's structured expression DSL and bound parameters (PRINCIPLES.md #17).
    RUBY
  end

  it "allows structured Sequel expressions" do
    expect_no_offenses(<<~RUBY)
      ds.where(queue: queue)
    RUBY
  end
end
