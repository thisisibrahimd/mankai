# frozen_string_literal: true

require "spec_helper"
require "mankai/workflows/testing"

RSpec.describe Mankai::Workflows do
  include Mankai::Workflows::Testing::Matchers
  describe "async, wait_all, and wait_any" do
    it "fans out activities concurrently and returns wait_all results in submission order" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          futures = %w[a b c].map do |name|
            async { activity!("activities.fetch", name: name) }
          end
          {"results" => wait_all(*futures)}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"fanout" => wf})
      env.stub_activity("activities.fetch") { |name:| "val:#{name}" }

      handle = env.start("fanout", id: "fanout-1").value!
      desc = env.describe("fanout-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"results" => %w[val:a val:b val:c]})

      # All three activities were scheduled before any completed
      events = env.history("fanout-1").value!
      first_three = events[1..3].map(&:type)
      expect(first_three).to eq(Array.new(3, Mankai::Workflows::Engine::Events::ACTIVITY_SCHEDULED))
      expect(events).to be_replayable_by(wf)
      expect(handle.workflow_id).to eq("fanout-1")
    end

    it "returns the first settled future from wait_any and allows cancelling the losers" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          winner_tag = nil
          cancellation_scope do |scope|
            slow = async { [:act, activity!("activities.slow")] }
            timer = async do
              self.sleep(5)
              [:timeout, "late"]
            end
            _winner, winner_tag = wait_any(slow, timer)
            scope.cancel("race_over")
          end
          {"winner" => winner_tag.first.to_s, "val" => winner_tag.last}
        end
      end

      slow_act = Class.new(Mankai::Workflows::Activity) do
        def call
          async_completion!
          nil
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"race" => wf},
        activities: {"activities.slow" => slow_act}
      )

      env.start("race", id: "race-timer-wins").value!
      env.advance_time(6)

      desc = env.describe("race-timer-wins").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"winner" => "timeout", "val" => "late"})
      expect(env.history("race-timer-wins").value!).to be_replayable_by(wf)
    end

    it "faults when max_concurrent_futures is exceeded" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          futures = Array.new(4) { |i| async { activity!("activities.work", n: i) } }
          {"results" => wait_all(*futures)}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"cap" => wf},
        max_concurrent_futures: 2
      )
      env.stub_activity("activities.work") { |n:| n }

      env.start("cap", id: "cap-1").value!
      desc = env.describe("cap-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::FAULTED)
      expect(desc.error.detail).to include("max_concurrent_futures")
    end

    it "replays deterministically across random activity completion interleavings" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          f1 = async do
            a = activity!("activities.step", name: "a1")
            b = activity!("activities.step", name: "a2")
            "#{a}+#{b}"
          end
          f2 = async do
            c = activity!("activities.step", name: "b1")
            "#{c}!"
          end
          f3 = async { activity!("activities.step", name: "c1") }
          {"out" => wait_all(f1, f2, f3)}
        end
      end

      rng = Random.new(2027)
      25.times do |trial|
        store = Mankai::Workflows::Stores::Memory.new
        container = {
          "workflows.interleave" => wf.new,
          "activities.step" => Class.new(Mankai::Workflows::Activity) do
            def call(name:)
              "done:#{name}"
            end
          end.new
        }
        queue = []
        dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
          enqueuer: lambda do |job_key, args, **|
            queue << [job_key.to_s, args]
            Dry::Monads::Success(true)
          end
        )
        registry = Mankai::Workflows::Registry.new(workflows: {"interleave" => "workflows.interleave"}, container: container)
        executor = Mankai::Workflows::Engine::Executor.new(
          store: store,
          registry: registry,
          dispatcher: dispatcher,
          clock: -> { Time.utc(2026, 6, 1, 12, 0, trial) }
        )
        client = Mankai::Workflows::Client.new(executor: executor)
        handle = client.start("interleave", id: "il-#{trial}").value!

        until queue.empty?
          # Pick a random job from the queue to scramble activity/task interleavings
          idx = rng.rand(queue.length)
          job_key, args = queue.delete_at(idx)
          case job_key
          when "mankai.workflows.task"
            executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
          when "mankai.workflows.activity_task"
            executor.execute_activity_attempt(
              workflow_id: args[:workflow_id],
              run_id: args[:run_id],
              seq: args[:seq],
              attempt: args[:attempt],
              input: args[:input] || {}
            )
          end
        end

        desc = client.describe(handle.workflow_id).value!
        expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
        expect(desc.result).to eq({"out" => ["done:a1+done:a2", "done:b1!", "done:c1"]})
        expect(client.history(handle.workflow_id).value!).to be_replayable_by(wf)
      end
    end
  end

  describe "cancellation_scope, with_timeout, and retrying" do
    it "cancels a child scope without affecting sibling scopes or parent" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          cancelled_branch = false
          nil

          keep_future = async { activity!("activities.keep") }
          cancellation_scope do |scope|
            f = async do
              self.sleep(60)
              "never"
            rescue Mankai::Workflows::CancelledError
              cancelled_branch = true
              "cancelled"
            end
            scope.cancel("abort_branch")
            f.value
          end

          keep_result = keep_future.value
          {"cancelled" => cancelled_branch, "kept" => keep_result}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"scope" => wf})
      env.stub_activity("activities.keep") { "survived" }

      env.start("scope", id: "scope-1").value!
      desc = env.describe("scope-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"cancelled" => true, "kept" => "survived"})
      expect(env.history("scope-1").value!).to be_replayable_by(wf)
    end

    it "raises TimeoutError (408) when with_timeout expires and cancels timer when block completes early" do
      timeout_wf = Class.new(Mankai::Workflows::Workflow) do
        signal :done

        def run
          with_timeout(10) do
            wait_for(:done)
            "finished"
          end
        rescue Mankai::Workflows::TimeoutError => exception
          {"timed_out" => true, "status" => exception.problem.status, "type" => exception.problem.type}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"to" => timeout_wf})
      env.start("to", id: "to-expire").value!
      env.advance_time(11)

      desc = env.describe("to-expire").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"timed_out" => true, "status" => 408, "type" => "timeout"})
      expect(env.history("to-expire").value!).to be_replayable_by(timeout_wf)

      # Early completion cancels the timeout timer
      env.start("to", id: "to-early").value!
      env.signal("to-early", :done, "ok").value!
      early_desc = env.describe("to-early").value!
      expect(early_desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(early_desc.result).to eq("finished")
      expect(env.history("to-early").value!).to be_replayable_by(timeout_wf)
    end

    it "retries a workflow block with durable sleep backoff using retrying" do
      attempts = 0
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          policy = Mankai::Workflows::RetryPolicy.new(max_attempts: 3, delay: 5, backoff: :exponential, jitter: 0.0..0.0)
          out = retrying(policy) do
            res = activity("activities.flaky")
            raise Mankai::Workflows::Error, "try again" if res.failure?

            res.value!
          end
          {"out" => out}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"retry-blk" => wf})
      env.stub_activity("activities.flaky") do
        attempts += 1
        attempts < 3 ? Dry::Monads::Failure(:transient) : "ok-on-3"
      end

      env.start("retry-blk", id: "rb-1").value!
      env.advance_time(5)
      env.advance_time(10)

      desc = env.describe("rb-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"out" => "ok-on-3"})
      expect(attempts).to eq(3)
      expect(env.history("rb-1").value!).to be_replayable_by(wf)
    end
  end
end
