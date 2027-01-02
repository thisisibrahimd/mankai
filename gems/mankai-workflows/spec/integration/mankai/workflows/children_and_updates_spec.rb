# frozen_string_literal: true

require "spec_helper"
require "mankai/workflows/testing"

RSpec.describe Mankai::Workflows do
  include Mankai::Workflows::Testing::Matchers
  describe "child workflows" do
    it "starts and awaits a child workflow returning Success, Failure[:child_faulted], and Failure[:child_cancelled]" do
      child_ok = Class.new(Mankai::Workflows::Workflow) do
        def run(value:)
          {"doubled" => value * 2}
        end
      end

      child_boom = Class.new(Mankai::Workflows::Workflow) do
        def run
          raise "child exploded"
        end
      end

      child_wait = Class.new(Mankai::Workflows::Workflow) do
        signal :never
        def run
          wait_for(:never)
        end
      end

      parent_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(mode:)
          case mode
          when "ok"
            res = child("child_ok", input: {value: 21})
            {"ok" => res.success?, "val" => res.value!}
          when "fault"
            res = child("child_boom")
            {"tag" => res.failure[0].to_s, "detail" => res.failure[1].detail}
          when "cancel"
            h = start_child("child_wait", id: "child-cancel-target")
            res = h.result
            {"tag" => res.failure[0].to_s}
          end
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {
          "parent" => parent_wf,
          "child_ok" => child_ok,
          "child_boom" => child_boom,
          "child_wait" => child_wait
        }
      )

      env.start("parent", id: "p-ok", mode: "ok").value!
      expect(env.describe("p-ok").value!.result).to eq({"ok" => true, "val" => {"doubled" => 42}})
      expect(env.history("p-ok").value!).to be_replayable_by(parent_wf)

      env.start("parent", id: "p-fault", mode: "fault").value!
      fault_desc = env.describe("p-fault").value!
      expect(fault_desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(fault_desc.result["tag"]).to eq("child_faulted")
      expect(fault_desc.result["detail"]).to include("child exploded")

      env.start("parent", id: "p-cancel", mode: "cancel").value!
      env.terminate("child-cancel-target", reason: "ops").value!
      env.drain!
      cancel_desc = env.describe("p-cancel").value!
      expect(cancel_desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(cancel_desc.result).to eq({"tag" => "child_cancelled"})
    end

    it "enforces max_child_depth and supports parent_close policies (:terminate, :request_cancel, :abandon)" do
      recursive_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(depth:)
          return {"done" => depth} if depth <= 0

          child("rec", input: {depth: depth - 1}).value!
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"rec" => recursive_wf},
        max_child_depth: 2
      )
      env.start("rec", id: "deep-1", depth: 3).value!
      # Depth 0 -> child depth 1 -> child depth 2 -> tries depth 3 -> faults!
      expect(env.describe("deep-1").value!.status).to eq(Mankai::Workflows::Status::FAULTED)

      child_wait = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        def run
          sig = wait_for(:go)
          {"got" => sig.data}
        rescue Mankai::Workflows::CancelledError
          {"cancelled" => true}
        end
      end

      parent_policy = Class.new(Mankai::Workflows::Workflow) do
        def run(child_id:, policy:)
          start_child("cw", id: child_id, parent_close: policy.to_sym)
          {"started" => child_id}
        end
      end

      env2 = Mankai::Workflows::Testing::Environment.new(
        workflows: {"pp" => parent_policy, "cw" => child_wait}
      )

      env2.start("pp", id: "p-term", child_id: "c-term", policy: "terminate").value!
      expect(env2.describe("c-term").value!.status).to eq(Mankai::Workflows::Status::CANCELLED)
      expect(env2.describe("c-term").value!.close_reason).to eq("terminated")

      env2.start("pp", id: "p-req", child_id: "c-req", policy: "request_cancel").value!
      expect(env2.describe("c-req").value!.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(env2.describe("c-req").value!.result).to eq({"cancelled" => true})

      env2.start("pp", id: "p-ab", child_id: "c-ab", policy: "abandon").value!
      expect(env2.describe("c-ab").value!.status).to eq(Mankai::Workflows::Status::WAITING)
      env2.signal("c-ab", :go, "still_alive").value!
      expect(env2.describe("c-ab").value!.result).to eq({"got" => "still_alive"})
    end

    it "resolves slice-qualified child workflow keys" do
      billing_child = Class.new(Mankai::Workflows::Workflow) do
        def run(amount:)
          {"billed" => amount}
        end
      end
      app_parent = Class.new(Mankai::Workflows::Workflow) do
        def run
          res = child("billing.charge", input: {amount: 99})
          res.value!
        end
      end

      slice_container = {"workflows.charge" => billing_child.new}
      app_container = {"workflows.app_parent" => app_parent.new}
      store = Mankai::Workflows::Stores::Memory.new
      queue = []
      dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
        enqueuer: lambda do |job_key, args, **|
          queue << [job_key.to_s, args]
          Dry::Monads::Success(true)
        end
      )
      registry = Mankai::Workflows::Registry.new(
        workflows: {"app_parent" => "workflows.app_parent", "billing.charge" => "billing:workflows.charge"},
        container: app_container,
        slice_resolver: ->(name) { name == "billing" ? slice_container : nil }
      )
      executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
      client = Mankai::Workflows::Client.new(executor: executor)
      client.start("app_parent", id: "slice-parent-1").value!
      until queue.empty?
        key, args = queue.shift
        executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id]) if key == "mankai.workflows.task"
      end

      expect(client.describe("slice-parent-1").value!.result).to eq({"billed" => 99})
    end
  end

  describe "synchronous updates" do
    let(:cart_workflow) do
      Class.new(Mankai::Workflows::Workflow) do
        signal :checkout
        signal :release_update

        update :add_item do
          schema do
            required(:sku).filled(:string)
            required(:qty).filled(:integer)
            optional(:gift).filled(:bool)
          end

          validate do |data|
            reject!("quantity must be positive") if data["qty"] <= 0
          end

          handle do |data|
            @items ||= []
            @items << data
            price = activity!("activities.price", sku: data["sku"], qty: data["qty"])
            {"count" => @items.length, "price" => price}
          end
        end

        update :wait_reply do
          schema do
            required(:tag).filled(:string)
          end

          handle do |data|
            sig = wait_for(:release_update)
            {"tag" => data["tag"], "checkout" => sig.data}
          end
        end

        update :boom do
          handle do |_data|
            raise "handler crash"
          end
        end

        def run
          @items = []
          wait_for(:checkout)
          {"items" => @items}
        end
      end
    end

    it "validates schema (checking key presence), rejects invalid updates without writing history, and returns replies" do
      env = Mankai::Workflows::Testing::Environment.new(workflows: {"cart" => cart_workflow})
      env.stub_activity("activities.price") { |sku:, qty:| "#{sku}:#{qty * 10}" }

      env.start("cart", id: "cart-1").value!
      hist_before = env.history("cart-1").value!.length

      # Undeclared update never dispatches via public_send
      expect(env.update("cart-1", :object_id)).to eq(Dry::Monads::Failure(:unknown_update))
      expect(env.update("cart-1", :missing_update)).to eq(Dry::Monads::Failure(:unknown_update))

      # Schema validation checks key presence (missing required keys / invalid false/nil)
      bad_schema = env.update("cart-1", :add_item, data: {sku: "A1"})
      expect(bad_schema).to be_failure
      expect(bad_schema.failure[0]).to eq(:invalid_input)

      bad_bool = env.update("cart-1", :add_item, data: {sku: "A1", qty: 1, gift: nil})
      expect(bad_bool).to be_failure
      expect(bad_bool.failure[0]).to eq(:invalid_input)

      # Validator rejection records NOTHING in history
      rejected = env.update("cart-1", :add_item, data: {sku: "A1", qty: 0})
      expect(rejected).to eq(Dry::Monads::Failure[:rejected, "quantity must be positive"])
      expect(env.history("cart-1").value!.length).to eq(hist_before)

      # Valid update with false boolean succeeds and executes activities inside handler
      ok = env.update("cart-1", :add_item, data: {sku: "A1", qty: 2, gift: false}, wait: 10)
      expect(ok).to eq(Dry::Monads::Success({"count" => 1, "price" => "A1:20"}))

      # Handler fault returns Failure[:faulted, problem]
      faulted = env.update("cart-1", :boom, wait: 10)
      expect(faulted).to be_failure
      expect(faulted.failure[0]).to eq(:faulted)
      expect(faulted.failure[1].detail).to include("handler crash")

      # Missing & closed workflows
      expect(env.update("missing-wf", :add_item, data: {sku: "A1", qty: 1})).to eq(Dry::Monads::Failure(:not_found))
      env.signal("cart-1", :checkout, "done").value!
      expect(env.update("cart-1", :add_item, data: {sku: "A1", qty: 1})).to eq(Dry::Monads::Failure(:closed))
      expect(env.history("cart-1").value!).to be_replayable_by(cart_workflow)
    end

    it "supports idempotent update_id, conflict detection, monotonic polling cap, and fetch_update" do
      sleeps = []
      mono = 0.0
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"cart" => cart_workflow},
        max_update_wait: 1.0,
        monotonic_clock: -> { mono },
        sleeper: lambda do |secs|
          sleeps << secs
          mono += secs
        end
      )
      env.stub_activity("activities.price") { |sku:, qty:| "#{sku}:#{qty}" }

      env.start("cart", id: "cart-2").value!

      # Caller requests wait: 30, capped to max_update_wait: 1.0, returns Failure[:pending, upd_id]
      pending_res = env.update("cart-2", :wait_reply, data: {tag: "t1"}, update_id: "upd_custom_1", wait: 30)
      expect(pending_res).to eq(Dry::Monads::Failure[:pending, "upd_custom_1"])
      expect(sleeps.sum).to be >= 1.0
      expect(sleeps.sum).to be <= 1.6

      # Repeating same update_id with different payload returns conflict
      conflict = env.update("cart-2", :wait_reply, data: {tag: "different"}, update_id: "upd_custom_1", wait: 0)
      expect(conflict).to eq(Dry::Monads::Failure[:update_id_conflict, "upd_custom_1"])

      # Now deliver release_update signal and drain -> handler completes -> fetch_update returns stored reply
      env.signal("cart-2", :release_update, "paid").value!
      expect(env.fetch_update("upd_custom_1")).to eq(Dry::Monads::Success({"tag" => "t1", "checkout" => "paid"}))

      # Idempotent repeat of already-completed update_id returns stored reply without re-running handler
      # (Note: workflow is closed now, so test idempotency on an open run too)
      env.start("cart", id: "cart-3").value!
      calls = 0
      env.stub_activity("activities.price") do |sku:, qty:|
        calls += 1
        "#{sku}:#{qty}"
      end
      r1 = env.update("cart-3", :add_item, data: {sku: "B2", qty: 3}, update_id: "upd_idem_1", wait: 0)
      expect(r1).to eq(Dry::Monads::Failure[:pending, "upd_idem_1"])
      env.drain!
      r2 = env.update("cart-3", :add_item, data: {sku: "B2", qty: 3}, update_id: "upd_idem_1", wait: 0)
      expect(r2).to eq(Dry::Monads::Success({"count" => 1, "price" => "B2:3"}))
      expect(calls).to eq(1)

      # Regression: update state mutation recorded before a signal MUST be visible after wait_for returns and on replay
      env.signal("cart-3", :checkout, "done").value!
      desc3 = env.describe("cart-3").value!
      expect(desc3.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc3.result["items"].length).to eq(1)
      expect(desc3.result["items"].first["sku"]).to eq("B2")
      expect(env.history("cart-3").value!).to be_replayable_by(cart_workflow)
    end
  end
end
