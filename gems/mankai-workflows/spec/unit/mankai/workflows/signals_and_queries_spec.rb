# frozen_string_literal: true

require "mankai/workflows/testing"

RSpec.describe "Workflow signals and read-only queries" do
  let(:approval_workflow) do
    Class.new(Mankai::Workflows::Workflow) do
      signal :approved do
        required(:by).filled(:string)
      end
      signal :rejected do
        required(:reason).filled(:string)
      end

      query :status do
        @status
      end

      def run(timeout: 3600)
        @status = "waiting for decision"
        sig = wait_for_any(:approved, :rejected, timeout: timeout)
        if sig.nil?
          @status = "timed_out"
          {"outcome" => "timeout"}
        else
          @status = sig.name.to_s
          {"outcome" => sig.name.to_s, "data" => sig.data, "signal_id" => sig.id}
        end
      end
    end
  end

  it "rejects undeclared signals and invalid signal data before recording anything" do
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"approval" => approval_workflow})
    env.start("approval", id: "ap-1").value!
    before_len = env.history("ap-1").value!.length

    expect(env.signal("ap-1", :nope)).to eq(Dry::Monads::Failure(:unknown_signal))
    bad = env.signal("ap-1", :approved, {by: 123})
    expect(bad).to be_failure
    expect(bad.failure.first).to eq(:invalid_data)
    expect(env.history("ap-1").value!.length).to eq(before_len)
  end

  it "delivers durable signals with sig_ ULIDs, supports wait_for_any and timeouts, and refuses closed runs" do
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"approval" => approval_workflow})
    env.start("approval", id: "ap-2").value!

    sig_id = env.signal("ap-2", :rejected, {by: "unused", reason: "too expensive"}).value!
    expect(sig_id).to match(/\Asig_[0-9a-hjkmnp-tv-z]{26}\z/)

    desc = env.describe("ap-2").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.result).to eq({
      "outcome" => "rejected",
      "data" => {"reason" => "too expensive"},
      "signal_id" => sig_id
    })

    expect(env.signal("ap-2", :approved, {by: "ada"})).to eq(Dry::Monads::Failure(:closed))

    env.start("approval", id: "ap-timeout", timeout: 60).value!
    env.advance_time(60)
    expect(env.describe("ap-timeout").value!.result).to eq({"outcome" => "timeout"})
  end

  it "buffers early signals in FIFO order and delivers them on later wait_for" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :step
      def run
        activity!("activities.pause")
        first = wait_for(:step)
        second = wait_for(:step)
        {"items" => [first.data, second.data]}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"buf" => wf})
    env.stub_activity("activities.pause", "ok")

    handle = env.client.start("buf", id: "buf-1").value!
    env.executor.run_workflow_task(workflow_id: handle.workflow_id, run_id: handle.run_id)

    # Signals arrive while activity is still running
    env.client.signal("buf-1", :step, "one").value!
    env.client.signal("buf-1", :step, "two").value!
    env.drain!

    expect(env.describe("buf-1").value!.result).to eq({"items" => %w[one two]})
  end

  it "supports atomic signal_with_start" do
    cart_wf = Class.new(Mankai::Workflows::Workflow) do
      signal :item_added
      def run
        first = wait_for(:item_added)
        {"first_item" => first.data}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"cart" => cart_wf})
    env.signal_with_start("cart", id: "cart-42", signal: :item_added, data: {"sku" => "book-1"}).value!

    desc = env.describe("cart-42").value!
    expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
    expect(desc.result).to eq({"first_item" => {"sku" => "book-1"}})
    expect(env.history("cart-42").value!.map(&:type)).to include("SignalReceived")
  end

  it "evaluates read-only queries without mutating history and rejects unknown queries" do
    env = Mankai::Workflows::Testing::Environment.new(workflows: {"approval" => approval_workflow})
    env.start("approval", id: "q-1").value!
    before_len = env.history("q-1").value!.length

    expect(env.query("q-1", :status)).to eq(Dry::Monads::Success("waiting for decision"))
    expect(env.query("q-1", :nonexistent)).to eq(Dry::Monads::Failure(:unknown_query))
    expect(env.history("q-1").value!.length).to eq(before_len)
  end
end
