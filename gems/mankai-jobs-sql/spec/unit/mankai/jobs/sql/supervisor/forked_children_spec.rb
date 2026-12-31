# frozen_string_literal: true

require "logger"
require "stringio"

RSpec.describe Mankai::Jobs::SQL::Supervisor::ForkedChildren do
  let(:fork_lock) { Mutex.new }
  let(:database) { double("database") }
  let(:spec) { Mankai::Jobs::SQL::Supervisor::Spec.new(kind: :worker, options: {}) }
  let(:children) do
    described_class.new(
      build: ->(*, **) {}, store: double("store"), logger: Logger.new(StringIO.new),
      on_error: ->(_error) {}, boot_timeout: 5, databases: [database], fork_lock: fork_lock
    )
  end

  # A connection in use by another thread at fork time leaves the child a copy of its lock, held
  # forever. The supervisor's threads take the fork lock while they use the database.
  it "disconnects and forks while holding the fork lock" do
    held = []
    allow(database).to receive(:disconnect) { held << [:disconnect, fork_lock.owned?] }
    allow(children).to receive(:fork) do
      held << [:fork, fork_lock.owned?]
      4242
    end

    children.start(spec, supervisor_id: "s1")
    expect(held).to eq([[:disconnect, true], [:fork, true]])
  end

  it "waits to fork until another thread releases the fork lock" do
    allow(database).to receive(:disconnect)
    allow(children).to receive(:fork).and_return(4242)
    entered = Queue.new
    release = Queue.new
    holder = Thread.new do
      fork_lock.synchronize do
        entered << true
        release.pop
      end
    end
    entered.pop

    starting = Thread.new { children.start(spec, supervisor_id: "s1") }
    Thread.pass until starting.status == "sleep"
    expect(children).not_to have_received(:fork)

    release << true
    [holder, starting].each(&:join)
    expect(children).to have_received(:fork).once
  end
end
