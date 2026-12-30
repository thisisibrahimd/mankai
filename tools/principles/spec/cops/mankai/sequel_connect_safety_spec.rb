# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::SequelConnectSafety, :config do
  it "registers an offense for Sequel.connect without block or keep_reference: false" do
    expect_offense(<<~RUBY)
      db = Sequel.connect(url, max_connections: 4)
           ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Pass `keep_reference: false` (or use block form) on `Sequel.connect` to avoid leaking `Sequel::DATABASES` references (PRINCIPLES.md #9).
    RUBY
  end

  it "allows keep_reference: false and block form" do
    expect_no_offenses(<<~RUBY)
      db = Sequel.connect(url, keep_reference: false)
      Sequel.connect(url) { |conn| conn.test_connection }
    RUBY
  end
end
