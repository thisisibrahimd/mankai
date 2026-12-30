# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::NoUnboundedInflate, :config do
  it "registers an offense for Zlib::Inflate.inflate" do
    expect_offense(<<~RUBY)
      Zlib::Inflate.inflate(payload)
      ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Avoid unbounded `Zlib::Inflate.inflate`; stream with `Zlib::Inflate.new` and enforce a maximum output size (PRINCIPLES.md #17).
    RUBY
  end

  it "allows streaming Zlib::Inflate.new" do
    expect_no_offenses(<<~RUBY)
      inflater = Zlib::Inflate.new
      inflater.inflate(chunk) { |piece| buffer << piece }
    RUBY
  end
end
