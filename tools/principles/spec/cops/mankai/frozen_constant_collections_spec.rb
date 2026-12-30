# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::FrozenConstantCollections, :config do
  it "registers offenses for unfrozen Hash, Array, and Set constants" do
    expect_offense(<<~RUBY)
      DEFAULTS = {a: 1}
      ^^^^^^^^^^^^^^^^^ Freeze constant collection `DEFAULTS` with `.freeze` (PRINCIPLES.md #3).
      NAMES = ["a", "b"]
      ^^^^^^^^^^^^^^^^^^ Freeze constant collection `NAMES` with `.freeze` (PRINCIPLES.md #3).
      ALLOWED = Set[:a, :b]
      ^^^^^^^^^^^^^^^^^^^^^ Freeze constant collection `ALLOWED` with `.freeze` (PRINCIPLES.md #3).
    RUBY
  end

  it "allows frozen constant collections" do
    expect_no_offenses(<<~RUBY)
      DEFAULTS = {a: 1}.freeze
      NAMES = %w[a b].freeze
      ALLOWED = Set[:a, :b].freeze
    RUBY
  end
end
