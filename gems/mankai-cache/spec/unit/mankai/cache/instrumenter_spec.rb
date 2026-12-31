# frozen_string_literal: true

require "dry/monitor"

RSpec.describe Mankai::Cache::Instrumenter do
  it "registers custom events safely across concurrent threads" do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = described_class.new(notifications)

    threads = Array.new(8) do |idx|
      Thread.new do
        20.times { |n| instrumenter.register(:"custom_#{n}") && instrumenter.register(:"thread_#{idx}_#{n}") }
      end
    end
    threads.each(&:join)

    expect { notifications.subscribe(:"mankai.cache.custom_0") { nil } }.not_to raise_error
    expect { notifications.subscribe(:"mankai.cache.thread_7_19") { nil } }.not_to raise_error
  end
end
