# frozen_string_literal: true

require "dry/monitor"

RSpec.describe Mankai::Jobs::Instrumenter do
  it "registers custom events safely across concurrent threads" do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = described_class.new(notifications)

    threads = Array.new(8) do |idx|
      Thread.new do
        20.times { |n| instrumenter.register(:"custom_#{n}", :"thread_#{idx}_#{n}") }
      end
    end
    threads.each(&:join)

    expect { notifications.subscribe(:"mankai.jobs.custom_0") { nil } }.not_to raise_error
    expect { notifications.subscribe(:"mankai.jobs.thread_7_19") { nil } }.not_to raise_error
  end

  it "does not double-fire subscribers when a subscriber raises after a succeeding block" do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = described_class.new(notifications)
    calls = []
    notifications.subscribe(instrumenter.event_id(:perform)) do |event|
      calls << event.payload
      raise "subscriber broke"
    end

    expect { instrumenter.instrument(:perform, job: "jobs.a") { :ok } }
      .to raise_error(RuntimeError, "subscriber broke")
    expect(calls.size).to eq(1)
    expect(calls.first).not_to have_key(:exception)
  end

  it "preserves the block exception when a subscriber raises on the error event" do
    notifications = Dry::Monitor::Notifications.new(:test)
    instrumenter = described_class.new(notifications)
    notifications.subscribe(instrumenter.event_id(:perform)) do |_event|
      raise "subscriber broke"
    end

    expect { instrumenter.instrument(:perform, job: "jobs.a") { raise ArgumentError, "job boom" } }
      .to raise_error(ArgumentError, "job boom")
  end
end
