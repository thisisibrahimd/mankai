# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoUnsafeEval, :config do
  it "registers offenses for eval and string-form class_eval" do
    expect_offense(<<~RUBY)
      eval(code)
      ^^^^^^^^^^ Avoid `eval`; use static Ruby constructs or block DSLs instead of evaluating code strings (PRINCIPLES.md #17).
      klass.class_eval("def foo; end")
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid `class_eval`; use static Ruby constructs or block DSLs instead of evaluating code strings (PRINCIPLES.md #17).
    RUBY
  end

  it "allows block-form instance_eval and class_eval" do
    expect_no_offenses(<<~RUBY)
      klass.class_eval { attr_reader :name }
      obj.instance_eval { reset! }
      obj.instance_eval(&block)
      klass.class_eval(&block)
    RUBY
  end
end
