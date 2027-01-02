# frozen_string_literal: true

require "logger"
require "securerandom"
require "stringio"

RSpec.describe "Determinism guards (FiberScheduler and CallGuard)" do
  let(:ids) { Mankai::Workflows::IDs.new }
  let(:t0) { Time.utc(2026, 6, 1, 11, 0, 0) }

  def build_run(run_id: ids.generate_run_id(time: t0))
    Mankai::Workflows::RunDescription.new(
      workflow_id: "wf-guard",
      run_id: run_id,
      type: "guarded",
      status: Mankai::Workflows::Status::RUNNING,
      queue: Mankai::Workflows::DEFAULT_QUEUE,
      input: {},
      history_length: 1,
      started_at: t0,
      updated_at: t0
    )
  end

  def started_history
    [
      Mankai::Workflows::HistoryEvent.new(
        seq: 1,
        type: Mankai::Workflows::Engine::Events::WORKFLOW_STARTED,
        data: {"type" => "guarded", "input" => {}},
        recorded_at: t0
      )
    ]
  end

  describe Mankai::Workflows::Engine::FiberScheduler do
    let(:replayer) { Mankai::Workflows::Engine::Replayer.new(ids: ids, guard_calls: false) }

    it "raises IllegalCallError on Kernel#sleep even when guard_calls is false" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          Kernel.sleep(0.1)
        end
      end

      expect {
        replayer.call(workflow: wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /Kernel#sleep.*sleep\(seconds\)/)

      expect(Fiber.scheduler).to be_nil
    end

    it "raises IllegalCallError on blocking IO even when guard_calls is false" do
      reader, writer = IO.pipe
      wf = Class.new(Mankai::Workflows::Workflow) do
        define_method(:run) { reader.read(1) }
      end

      expect {
        replayer.call(workflow: wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /Blocking IO/)

      expect(Fiber.scheduler).to be_nil
    ensure
      reader&.close
      writer&.close
    end

    it "supports contended Mutex locking cleanly across threads" do
      mutex = Mutex.new
      locked_signal = Queue.new
      release_signal = Queue.new
      entered = false

      holder = Thread.new do
        mutex.synchronize do
          locked_signal << :locked
          release_signal.pop
        end
      end

      locked_signal.pop

      wf = Class.new(Mankai::Workflows::Workflow) do
        define_method(:run) do
          mutex.synchronize { entered = true }
          {"ok" => entered}
        end
      end

      runner = Thread.new do
        replayer.call(workflow: wf.new, run: build_run, history: started_history)
      end

      Thread.pass until runner.status == "sleep" || !runner.alive?
      release_signal << :release

      holder.join
      outcome = runner.value
      expect(entered).to be(true)
      expect(outcome.commands.first.result).to eq({"ok" => true})
      expect(Fiber.scheduler).to be_nil
    end
  end

  describe Mankai::Workflows::Engine::CallGuard do
    let(:replayer) { Mankai::Workflows::Engine::Replayer.new(ids: ids, guard_calls: true) }

    it "raises IllegalCallError naming Time.now, workflow, line, and suggestion" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          Time.now
        end
      end

      expect {
        replayer.call(workflow: wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /Time\.now.*determinism_guards_spec\.rb:\d+.*`now`/)
    end

    it "blocks SecureRandom, ENV, and File reads inside workflow code" do
      rand_wf = Class.new(Mankai::Workflows::Workflow) { def run = SecureRandom.uuid }
      env_wf = Class.new(Mankai::Workflows::Workflow) { def run = ENV["PATH"] }
      file_wf = Class.new(Mankai::Workflows::Workflow) { def run = File.exist?(__FILE__) }

      expect {
        replayer.call(workflow: rand_wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /SecureRandom\.uuid/)

      expect {
        replayer.call(workflow: env_wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /ENV\.\[\]/)

      expect {
        replayer.call(workflow: file_wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError, /File\.exist\?/)
    end

    it "allows library code such as stdlib Logger reading Time.now while workflow code runs" do
      io = StringIO.new
      logger = Logger.new(io)
      wf = Class.new(Mankai::Workflows::Workflow) do
        define_method(:run) do
          logger.info("hello from workflow")
          {"logged" => true}
        end
      end

      outcome = replayer.call(workflow: wf.new, run: build_run, history: started_history)
      expect(outcome.commands.first.result).to eq({"logged" => true})
      expect(io.string).to include("hello from workflow")
    end

    it "always disables the TracePoint in ensure so normal code outside workflows works" do
      wf = Class.new(Mankai::Workflows::Workflow) { def run = Time.now }

      expect {
        replayer.call(workflow: wf.new, run: build_run, history: started_history)
      }.to raise_error(Mankai::Workflows::IllegalCallError)

      expect { Time.now }.not_to raise_error
    end

    it "does not crash when workflow code invokes methods on a BasicObject proxy" do
      proxy_class = Class.new(BasicObject) do
        def value = "ok"

        def method_missing(name, *)
          ::Kernel.raise(::ArgumentError, "unexpected #{name}")
        end

        def respond_to_missing?(*) = false
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        define_method(:run) { {"v" => proxy_class.new.value} }
      end

      outcome = replayer.call(workflow: wf.new, run: build_run, history: started_history)
      expect(outcome.commands.first.result).to eq({"v" => "ok"})
    end

    it "pauses CallGuard while lazily resolving an activity from the container" do
      act_class = Class.new(Mankai::Workflows::Activity) { def call = "done" }
      lazy_container = Object.new
      lazy_container.define_singleton_method(:key?) { |key| key == "activities.lazy" }
      lazy_container.define_singleton_method(:[]) do |_key|
        # Simulate autoloading side effects (e.g. Dry::System reading magic comments / Time.now)
        Time.now
        act_class.new
      end
      registry = Mankai::Workflows::Registry.new(container: lazy_container, workflows: {})

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity!("activities.lazy")
        end
      end

      outcome = replayer.call(workflow: wf.new, run: build_run, history: started_history, registry: registry)
      expect(outcome.commands.first).to be_a(Mankai::Workflows::Engine::Commands::ScheduleActivity)
    end
  end
end
