# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Wakeup do
  let(:echo_job) { Class.new(Mankai::Jobs::Job) { define_method(:call) { |**| Success() } } }

  # Stands in for a cross-process listener (PostgreSQL or SQLite).
  let(:fake_remote) do
    Class.new do
      attr_accessor :healthy
      attr_reader :receiver, :stopped

      def signal(_db, _queues) = nil
      def listener(**) = self
      def start(receiver) = @receiver = receiver
      def stop = @stopped = true
      def healthy? = healthy
    end.new
  end

  describe "in-process wake-ups" do
    let(:hub) { described_class::Hub.new }
    let(:mechanism) { described_class::Mechanism.new(hub: hub) }
    let(:stack) { build_stack({"jobs.echo" => echo_job.new}, wakeup: mechanism) }
    let(:wakes) { [] }

    def listen(queues)
      mechanism.listen(queues, process_id: nil, events: stack.store, wake: -> { wakes << :wake })
    end

    it "wakes a worker once the enqueuing transaction commits" do
      listen(["*"])
      DB.transaction do
        stack.enqueuer.call("jobs.echo")
        expect(wakes).to be_empty
      end

      expect(wakes).to eq([:wake])
    end

    it "doesn't wake anyone when an app transaction that joined the enqueue rolls back" do
      listen(["*"])
      DB.transaction(rollback: :always) { stack.enqueuer.call("jobs.echo") }

      expect(wakes).to be_empty
      expect(stack.store.admin.counts[:ready]).to eq(0)
    end

    it "wakes only workers whose queues match" do
      listen(["reports"])
      stack.enqueuer.call("jobs.echo", {}, queue: "mailers")
      expect(wakes).to be_empty

      listen(["mail*"])
      stack.enqueuer.call("jobs.echo", {}, queue: "mailers")
      expect(wakes).to eq([:wake])
    end

    it "stops waking a worker after it stops" do
      listen(["*"]).stop
      stack.enqueuer.call("jobs.echo")

      expect(wakes).to be_empty
    end
  end

  describe "subscriptions" do
    let(:wakes) { [] }

    def subscribe(remote, queues: ["default"])
      described_class::Mechanism.new(hub: described_class::Hub.new, remote: remote)
        .listen(queues, process_id: 1, events: nil, wake: -> { wakes << :wake })
    end

    it "treats an empty queue list from a listener as any queue" do
      subscribe(fake_remote)
      fake_remote.receiver.call([])
      fake_remote.receiver.call(["other"])

      expect(wakes).to eq([:wake])
    end

    it "is cross-process only while its listener is healthy" do
      fake_remote.healthy = true
      subscription = subscribe(fake_remote)
      expect(subscription.cross_process?).to be(true)

      fake_remote.healthy = false
      expect(subscription.cross_process?).to be(false)
      expect(subscribe(nil).cross_process?).to be(false)
    end

    it "stops its listener" do
      subscribe(fake_remote).stop

      expect(fake_remote.stopped).to be(true)
    end
  end

  describe "workers" do
    let(:stack) { build_stack({"jobs.echo" => echo_job.new}) }
    let(:tracked_workers) { [] }

    def worker(wakeup)
      Mankai::Jobs::SQL::Processes::Worker.new(
        store: stack.store, logger: null_logger, queues: ["*"], threads: 1, polling_interval: 0.2,
        fallback_polling_interval: 5, runner: stack.runner, wakeup: wakeup
      ).tap do |instance|
        instance.send(:boot)
        tracked_workers << instance
      end
    end

    after do
      tracked_workers.each do |instance|
        instance.stop
        instance.send(:shutdown)
      end
    end

    it "polls every fallback_polling_interval while its listener is healthy, else every polling_interval" do
      fake_remote.healthy = true
      current_worker = worker(described_class::Mechanism.new(remote: fake_remote))
      expect(current_worker.send(:poll)).to eq(5)

      fake_remote.healthy = false
      expect(current_worker.send(:poll)).to eq(0.2)
    end

    it "keeps polling_interval with in-process wake-ups only" do
      current_worker = worker(described_class::Mechanism.new(hub: described_class::Hub.new))

      expect(current_worker.send(:poll)).to eq(0.2)
    end

    it "ends its sleep early on a wake-up, and stops its listener on shutdown" do
      fake_remote.healthy = true
      current_worker = worker(described_class::Mechanism.new(remote: fake_remote))
      thread = Thread.new { current_worker.send(:work) }
      Thread.pass until thread.status == "sleep"
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stack.enqueuer.call("jobs.echo")
      fake_remote.receiver.call(["default"])

      eventually(timeout: 2) { stack.store.admin.counts[:finished] == 1 }
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
      current_worker.stop
      thread.join(5)
      current_worker.send(:shutdown)
      tracked_workers.delete(current_worker)
      expect(fake_remote.stopped).to be(true)
    end
  end

  describe "listeners" do
    let(:events) { [] }
    let(:recorder) do
      recorded = events
      Object.new.tap { |o| o.define_singleton_method(:event) { |name, **payload| recorded << [name, payload] } }
    end
    let(:connects) { Queue.new }
    let(:tracked_listeners) { [] }

    # A listener that listens until #drop! is called, then fails like a dropped connection.
    def listener_class
      Class.new(described_class::Listener) do
        const_set(:MECHANISM, :fake)

        def initialize(**)
          super
          @signals = Queue.new
        end

        def drop!
          @signals << :drop
        end

        def stop
          @signals << :stop
          super
        end

        private

        def listen(_db, ready)
          ready.call
          signal = @signals.pop
          raise Sequel::DatabaseDisconnectError, "dropped" if signal == :drop && !stopping?
        end
      end
    end

    def track_listener(listener)
      tracked_listeners << listener
      listener
    end

    def start_listener(receiver = ->(_) {})
      track_listener(
        listener_class.new(connect: -> { connects << Process.clock_gettime(Process::CLOCK_MONOTONIC) },
          process_id: 1, events: recorder, min_backoff: 0.05).start(receiver)
      )
    end

    after { tracked_listeners.each(&:stop) }

    it "reconnects after the shortest backoff each time a working connection drops" do
      listener = start_listener
      times = [connects.pop]
      3.times do
        eventually(timeout: 2) { listener.healthy? }
        listener.drop!
        times << connects.pop
      end

      expect(times.each_cons(2).map { |a, b| b - a }.max).to be < 0.15
      expect(events.map(&:first)).to eq(%i[wakeup_lost wakeup_restored] * 3)
    end

    it "wakes its worker for any queue when a working connection drops" do
      heard = Queue.new
      listener = start_listener(->(queues) { heard << queues })
      eventually(timeout: 2) { listener.healthy? }
      listener.drop!

      expect(heard.pop(timeout: 2)).to eq([])
    end

    it "stops within its stop timeout while a connect hangs" do
      entered = Queue.new
      blocker = Queue.new
      listener = track_listener(
        listener_class.new(
          connect: lambda {
            entered << true
            blocker.pop
          },
          process_id: 1, events: recorder, stop_timeout: 0.1
        ).start(->(_) {})
      )
      entered.pop

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      listener.stop
      tracked_listeners.delete(listener)
      blocker.close

      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    end

    it "doesn't wake its worker when it never connected" do
      heard = Queue.new
      track_listener(
        listener_class.new(connect: -> { raise Sequel::DatabaseConnectionError, "refused" },
          process_id: 1, events: recorder, min_backoff: 0.05).start(->(queues) { heard << queues })
      )
      eventually(timeout: 2) { events.any? }

      expect(heard.pop(timeout: 0.2)).to be_nil
    end

    it "closes its pause sleeper when the listener thread exits after a delayed connect" do
      entered = Queue.new
      release = Queue.new
      listener = track_listener(
        listener_class.new(
          connect: lambda {
            entered << true
            release.pop
            nil
          },
          process_id: 1, events: recorder, stop_timeout: 0.05
        ).start(->(_) {})
      )
      entered.pop

      pause = listener.instance_variable_get(:@pause)
      thread = listener.instance_variable_get(:@thread)
      listener.stop
      expect(listener.healthy?).to be(false)
      release << true
      thread.join(2)
      tracked_listeners.delete(listener)

      expect(pause.instance_variable_get(:@reader)).to be_closed
      expect(pause.instance_variable_get(:@writer)).to be_closed
    end

    it "keeps reconnecting when wakeup_lost event or receiver raises" do
      recorded = events
      broken_events = Object.new
      broken_events.define_singleton_method(:event) do |name, **|
        recorded << name
        raise "event hook failed" if name == :wakeup_lost
      end
      broken_receiver = ->(_) { raise "receiver failed" }
      listener = track_listener(
        listener_class.new(
          connect: -> { connects << Process.clock_gettime(Process::CLOCK_MONOTONIC) },
          process_id: 1, events: broken_events, min_backoff: 0.02
        ).start(broken_receiver)
      )

      connects.pop
      eventually(timeout: 2) { listener.healthy? }
      listener.drop!
      connects.pop
      eventually(timeout: 2) { recorded.include?(:wakeup_restored) }

      expect(recorded).to eq(%i[wakeup_lost wakeup_restored])
    end

    it "stops promptly during a long reconnect backoff and ignores listening after stop" do
      listener = track_listener(
        listener_class.new(
          connect: -> { raise Sequel::DatabaseConnectionError, "refused" },
          process_id: 1, events: recorder, min_backoff: 30
        ).start(->(_) {})
      )
      eventually(timeout: 2) { events.any? }

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      listener.stop
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1

      listener.send(:listening)
      expect(listener.healthy?).to be(false)
      tracked_listeners.delete(listener)
    end
  end

  describe "Hub across fork", if: Process.respond_to?(:fork) do
    it "drops inherited parent subscribers in a forked child" do
      hub = described_class::Hub.new
      parent_called = false
      hub.subscribe(->(_) { parent_called = true })

      DB.disconnect
      reader, writer = IO.pipe
      pid = fork do
        reader.close
        child_called = false
        hub.subscribe(->(_) { child_called = true })
        hub.send(:deliver, ["default"])
        writer.write("#{parent_called},#{child_called}")
        writer.close
        exit!(0)
      end
      writer.close
      result = reader.read
      reader.close
      Process.wait(pid)

      expect(result).to eq("false,true")
    end
  end
end
