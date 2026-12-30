# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoDynamicDispatch, :config do
  it "registers an offense for send, __send__, const_get, and method_missing" do
    expect_offense(<<~RUBY)
      obj.send(:foo)
      ^^^^^^^^^^^^^^ Avoid dynamic dispatch (`send`); use explicit calls or constant references (PRINCIPLES.md #1).
      obj.__send__(:bar)
      ^^^^^^^^^^^^^^^^^^ Avoid dynamic dispatch (`__send__`); use explicit calls or constant references (PRINCIPLES.md #1).
      Object.const_get(name)
      ^^^^^^^^^^^^^^^^^^^^^^ Avoid dynamic dispatch (`const_get`); use explicit calls or constant references (PRINCIPLES.md #1).

      def method_missing(name, *)
          ^^^^^^^^^^^^^^ Avoid dynamic dispatch (`method_missing`); use explicit calls or constant references (PRINCIPLES.md #1).
      end
    RUBY
  end

  it "does not register an offense for explicit calls or public_send" do
    expect_no_offenses(<<~RUBY)
      obj.foo
      logger.public_send(level, message)
    RUBY
  end
end
