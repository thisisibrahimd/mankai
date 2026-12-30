# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoStructNew, :config do
  it "registers an offense for Struct.new" do
    expect_offense(<<~RUBY)
      Item = Struct.new(:id, :name)
             ^^^^^^^^^^^^^^^^^^^^^^ Use `Data.define` instead of `Struct.new` for value objects (PRINCIPLES.md #4).
    RUBY
  end

  it "allows Data.define" do
    expect_no_offenses(<<~RUBY)
      Item = Data.define(:id, :name)
    RUBY
  end
end
