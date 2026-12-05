# frozen_string_literal: true

module SQLSocketsSpecHelpers
  # A clock tests can move forward.
  #
  # @api private
  # @since 0.1.0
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
end
