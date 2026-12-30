# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::KeyPresenceCheck, :config do
  it "registers an offense for truthy guard value && !value.is_a?(Hash)" do
    expect_offense(<<~RUBY)
      value = payload.delete("attrs")
      raise ProtocolError if value && !value.is_a?(Hash)
                             ^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid truthiness guard `value && !value.is_a?(...)`, which silently accepts `false`; check `Hash#key?` or `!value.nil?` instead (PRINCIPLES.md #17).
    RUBY
  end

  it "allows explicit nil or key presence checks" do
    expect_no_offenses(<<~RUBY)
      value = payload.delete("attrs")
      raise ProtocolError if !value.nil? && !value.is_a?(Hash)
    RUBY
  end
end
