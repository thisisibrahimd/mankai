# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::StructuredLogging, :config do
  it "registers an offense for flat interpolated [mankai-*] logger strings" do
    expect_offense(<<~RUBY)
      @logger.info("[mankai-jobs] enqueued id=\#{id}")
                   ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ Use structured logger kwargs (and `#tagged`) instead of flat interpolated `[mankai-*]` log strings (PRINCIPLES.md #13).
    RUBY
  end

  it "allows structured kwargs logging" do
    expect_no_offenses(<<~RUBY)
      @logger.info("enqueued", id: id)
    RUBY
  end
end
