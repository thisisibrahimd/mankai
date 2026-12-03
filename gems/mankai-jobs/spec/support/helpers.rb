# frozen_string_literal: true

require "logger"
require "stringio"

module JobsSpecHelpers
  # A clock tests can move forward.
  class FakeClock
    attr_accessor :now

    def initialize(now = Time.utc(2026, 1, 1, 12, 0, 0))
      @now = now
    end

    def call
      @now
    end

    def advance(seconds)
      @now += seconds
    end
  end

  def null_logger
    Logger.new(StringIO.new)
  end
end

FakeClock = JobsSpecHelpers::FakeClock
