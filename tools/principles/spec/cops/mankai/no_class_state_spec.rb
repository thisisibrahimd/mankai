# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoClassState, :config do
  it "registers offenses for class variables, Singleton, and class-level ivars" do
    expect_offense(<<~RUBY)
      class Registry
        include Singleton
        ^^^^^^^^^^^^^^^^^ Avoid `include Singleton`; instantiate and inject dependencies explicitly (PRINCIPLES.md #2).
        @@items = []
        ^^^^^^^^^^^^ Avoid class variables (`@@items`); pass state explicitly via dependency injection (PRINCIPLES.md #2).

        def self.register(item)
          @items = item
          ^^^^^^^^^^^^^ Avoid mutable class-level state (`@items`); inject state into instances (PRINCIPLES.md #2).
        end
      end
    RUBY
  end

  it "allows instance ivars and @gem_loader" do
    expect_no_offenses(<<~RUBY)
      class Registry
        def self.gem_loader
          @gem_loader ||= Object.new
        end

        def initialize(items)
          @items = items
        end
      end
    RUBY
  end
end
