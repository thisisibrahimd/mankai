# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoMutableAttrReader, :config do
  it "registers an offense when attr_reader exposes a mutable internal collection" do
    expect_offense(<<~RUBY)
      class MemoryBackend
        attr_reader :outcomes
                    ^^^^^^^^^ Avoid bare `attr_reader :outcomes` for mutable internal collection `@outcomes`; return a defensive copy under lock or freeze it (PRINCIPLES.md #3).

        def initialize
          @outcomes = []
        end

        def record(item)
          @outcomes << item
        end
      end
    RUBY
  end

  it "allows frozen collections and defensive copy methods" do
    expect_no_offenses(<<~RUBY)
      class MemoryBackend
        attr_reader :options

        def initialize(options)
          @options = options.dup.freeze
          @outcomes = []
        end

        def outcomes
          @outcomes.dup
        end
      end
    RUBY
  end
end
