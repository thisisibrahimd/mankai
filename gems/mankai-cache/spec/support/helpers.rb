# frozen_string_literal: true

module CacheSpecHelpers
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

  # A record with a cache key and version, like an entity would have.
  Book = Struct.new(:id, :updated_at) do
    def cache_key
      "books/#{id}"
    end

    def cache_version
      updated_at.to_i.to_s
    end
  end
end

FakeClock = CacheSpecHelpers::FakeClock
