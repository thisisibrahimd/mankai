# frozen_string_literal: true

require "base64"
require "mankai/workflows/testing"

RSpec.describe "Mankai::Workflows::SQL Phase 2 composition" do
  let(:store) { Mankai::Workflows::SQL::Store.new(db: DB) }
  let(:ids) { Mankai::Workflows::IDs.new }
  let(:base_time) { Time.utc(2026, 7, 1, 12, 0, 0) }

  describe "parent cancel vs child completion race (deadlock-free lock ordering)" do
    it "never deadlocks when parent cancel and child completion race concurrently" do
      child_wf = Class.new(Mankai::Workflows::Workflow) do
        signal :finish

        def run
          sig = wait_for(:finish)
          {"done" => sig.data}
        end
      end

      parent_wf = Class.new(Mankai::Workflows::Workflow) do
        def run(child_id:)
          res = child("child", id: child_id, parent_close: :terminate)
          {"child_ok" => res.success?}
        end
      end

      # Run 5 concurrent race iterations across threads on the shared SQL database
      5.times do |i|
        parent_id = "race-parent-#{i}"
        child_id = "race-child-#{i}"
        container = {
          "workflows.parent" => parent_wf.new,
          "workflows.child" => child_wf.new
        }
        registry = Mankai::Workflows::Registry.new(
          workflows: {"parent" => "workflows.parent", "child" => "workflows.child"},
          container: container
        )
        dispatcher = Mankai::Workflows::Engine::Dispatcher.new(enqueuer: ->(*, **) { Dry::Monads::Success(true) })
        executor = Mankai::Workflows::Engine::Executor.new(
          store: store,
          registry: registry,
          dispatcher: dispatcher,
          clock: -> { base_time + i }
        )
        client = Mankai::Workflows::Client.new(executor: executor)

        parent_handle = client.start("parent", id: parent_id, child_id: child_id).value!
        executor.run_workflow_task(workflow_id: parent_id, run_id: parent_handle.run_id)
        child_run = store.find_open_run(child_id)
        expect(child_run).not_to be_nil
        executor.run_workflow_task(workflow_id: child_id, run_id: child_run.run_id)

        # Deliver finish signal to child so child task is ready to complete
        client.signal(child_id, :finish, "ok-#{i}").value!

        errors = []
        t1 = Thread.new do
          client.terminate(parent_id, reason: "race_terminate")
        rescue StandardError => exception
          errors << exception
        end
        t2 = Thread.new do
          executor.run_workflow_task(workflow_id: child_id, run_id: child_run.run_id)
        rescue StandardError => exception
          errors << exception
        end
        t1.join(10)
        t2.join(10)

        expect(errors).to eq([])
        expect(client.describe(parent_id).value!.status).to eq(Mankai::Workflows::Status::CANCELLED)
        child_status = client.describe(child_id).value!.status
        expect([Mankai::Workflows::Status::COMPLETED, Mankai::Workflows::Status::CANCELLED]).to include(child_status)
      end
    end
  end

  describe "unique token_digest index, codec ciphertext at rest, and SQL search filtering" do
    let(:xor_codec) do
      Class.new do
        def encode(bytes)
          "CIPHER:" + Base64.strict_encode64(bytes.reverse)
        end

        def decode(bytes)
          raise "corrupt" unless bytes.start_with?("CIPHER:")

          Base64.strict_decode64(bytes.delete_prefix("CIPHER:")).reverse
        end
      end.new
    end

    it "enforces unique token_digest across workflow_activities" do
      r1 = store.create_run(
        workflow_id: "tok-1", run_id: ids.generate_run_id(time: base_time),
        type: "t", queue: "mankai-workflows", input: {}, started_at: base_time
      ).value!
      r2 = store.create_run(
        workflow_id: "tok-2", run_id: ids.generate_run_id(time: base_time + 1),
        type: "t", queue: "mankai-workflows", input: {}, started_at: base_time + 1
      ).value!

      store.create_activity(
        run_id: r1.run_id, seq: 2, key: "activities.a", queue: "default",
        retry_policy: {}, timeouts: {}, scheduled_at: base_time
      )
      store.create_activity(
        run_id: r2.run_id, seq: 2, key: "activities.a", queue: "default",
        retry_policy: {}, timeouts: {}, scheduled_at: base_time
      )
      store.claim_activity_attempt(run_id: r1.run_id, seq: 2, attempt: 1, started_at: base_time)
      store.claim_activity_attempt(run_id: r2.run_id, seq: 2, attempt: 1, started_at: base_time)

      digest = "f" * 64
      expect(store.set_activity_completion_token(run_id: r1.run_id, seq: 2, attempt: 1, token_digest: digest)).to be(true)
      expect {
        store.set_activity_completion_token(run_id: r2.run_id, seq: 2, attempt: 1, token_digest: digest)
      }.to raise_error(Sequel::UniqueConstraintViolation)
    end

    it "stores ciphertext in SQL payload columns with a codec while keeping search attributes queryable and UTC-normalized" do
      enc_store = Mankai::Workflows::SQL::Store.new(db: DB, codec: xor_codec)
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run(secret:)
          upsert_search_attributes("flagged" => false, "score" => 42, "due_at" => Time.utc(2026, 9, 1, 8, 30, 0))
          {"secret" => secret, "memo" => info.memo}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"sec" => wf},
        store: enc_store,
        search_attributes: {"flagged" => :boolean, "score" => :integer, "due_at" => :time}
      )

      handle = env.start(
        "sec",
        id: "sql-codec-1",
        memo: {"note" => "private_memo"},
        secret: "super_secret_val"
      ).value!

      desc = env.describe("sql-codec-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"secret" => "super_secret_val", "memo" => {"note" => "private_memo"}})

      raw_run = DB[:workflow_runs].where(run_id: handle.run_id).first
      expect(raw_run[:input]).to start_with("CIPHER:")
      expect(raw_run[:input]).not_to include("super_secret_val")
      expect(raw_run[:memo]).to start_with("CIPHER:")
      expect(raw_run[:memo]).not_to include("private_memo")
      expect(raw_run[:result]).to start_with("CIPHER:")
      expect(raw_run[:result]).not_to include("super_secret_val")

      # Search attributes remain queryable via Sequel DSL (including false & UTC time)
      listed = env.list(where: {"flagged" => false, "score" => 40..50}).value!
      expect(listed.items.map(&:workflow_id)).to eq(["sql-codec-1"])
      expect(desc.search_attributes["due_at"]).to be_utc
    end
  end
end
