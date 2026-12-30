# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoMonkeyPatching, :config do
  it "registers offenses for refine, using, and classes outside Mankai" do
    expect_offense(<<~RUBY)
      class String
            ^^^^^^ Do not define or reopen `String` outside the `Mankai` namespace (PRINCIPLES.md #14).
        refine Integer do; end
        ^^^^^^^^^^^^^^ Avoid `refine` refinements in gem library code (PRINCIPLES.md #14).
      end

      using SomeRefinement
      ^^^^^^^^^^^^^^^^^^^^ Avoid `using` refinements in gem library code (PRINCIPLES.md #14).
    RUBY
  end

  it "allows classes and modules nested under Mankai" do
    expect_no_offenses(<<~RUBY)
      module Mankai
        module Cache
          class Entry; end
        end
      end
    RUBY
  end
end
