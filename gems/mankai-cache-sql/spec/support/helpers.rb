# frozen_string_literal: true

module CacheSQLSpecHelpers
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

  def entries
    DB[Mankai::Cache::SQL::Store::DEFAULT_TABLE]
  end
end
FakeClock = CacheSQLSpecHelpers::FakeClock
