# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoInPlaceFreeze, :config do
  it "registers an offense when freezing a method parameter directly" do
    expect_offense(<<~RUBY)
      def initialize(params:)
        @params = params.freeze
                  ^^^^^^^^^^^^^ Do not freeze caller-owned parameter `params` in place; use `params.dup.freeze` (PRINCIPLES.md #4).
      end
    RUBY
  end

  it "allows duplicating before freezing" do
    expect_no_offenses(<<~RUBY)
      def initialize(params:)
        @params = params.dup.freeze
      end
    RUBY
  end
end
