# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::YardApiAndSince, :config do
  it "registers offenses for missing @api/@since tags and @api public under private" do
    expect_offense(<<~RUBY)
      module Mankai
        class Foo
              ^^^ Missing YARD `@api` and `@since` tags (PRINCIPLES.md #15).
          # @api public
          def bar; end
              ^^^ Missing YARD `@since X.Y.Z` tag (PRINCIPLES.md #15).

          private

          # @api public
          # @since 0.1.0
          def secret; end
              ^^^^^^ Do not tag a `private` member with `@api public`; use `@api private` (PRINCIPLES.md #15).
        end
      end
    RUBY
  end

  it "allows documented classes, Data.define, attr_reader, methods, and namespace wrappers" do
    expect_no_offenses(<<~RUBY)
      module Mankai
        module Cache
          # @api public
          # @since 0.1.0
          VERSION = "0.1.0"

          # @api public
          # @since 0.1.0
          Entry = Data.define(:key) do
            # @api public
            # @since 0.1.0
            def label
              key
            end
          end

          # @api public
          # @since 0.1.0
          class Store
            # @api public
            # @since 0.1.0
            attr_reader :name

            # @api public
            # @since 0.1.0
            def initialize(name)
              @name = name
            end

            private

            # @api private
            # @since 0.1.0
            def helper; end
          end
        end
      end
    RUBY
  end
end
