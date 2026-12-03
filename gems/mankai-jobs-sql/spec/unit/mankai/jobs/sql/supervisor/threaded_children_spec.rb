# frozen_string_literal: true

require "logger"
require "stringio"

RSpec.describe Mankai::Jobs::SQL::Supervisor::ThreadedChildren do
  let(:fake_process) do
    Class.new do
      attr_reader :kind

      def initialize(kind, runs)
        @kind = kind
        @runs = runs
        @queue = Queue.new
      end

      def run
        @runs << kind
        @queue.pop # blocks until #stop or #crash
      end

      def stop
        @queue << :stop
      end
    end
  end
  let(:runs) { Queue.new }
  let(:built) { [] }
  let(:build) do
    lambda do |spec, supervisor_id:|
      fake_process.new(spec.kind, runs).tap { |process| built << [process, supervisor_id] }
    end
  end
  let(:log) { StringIO.new }
  let(:children) { described_class.new(build: build, logger: Logger.new(log), on_error: ->(error) { raise error }) }
  let(:spec) { Mankai::Jobs::SQL::Supervisor::Spec.new(kind: :worker, options: {}) }

  it "starts a thread per process, restarts dead ones and stops them" do
    children.start(spec, supervisor_id: 7)
    expect(runs.pop).to eq(:worker)
    expect(built.map(&:last)).to eq([7])

    built.first.first.stop
    deadline = Time.now + 2
    until built.size == 2 || Time.now > deadline
      children.replace_dead(supervisor_id: 7)
      sleep 0.01
    end
    expect(runs.pop).to eq(:worker)
    expect(log.string).to include("worker thread exited; restarting")

    children.stop(timeout: 1)
    expect(children).to be_empty
  end

  it "kills threads that do not stop" do
    children.start(spec, supervisor_id: 7)
    runs.pop
    children.terminate
    expect(children).to be_empty
  end
end
