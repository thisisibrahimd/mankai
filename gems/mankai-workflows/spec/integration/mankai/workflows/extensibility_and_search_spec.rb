# frozen_string_literal: true

require "spec_helper"
require "base64"
require "dry/monitor"
require "mankai/workflows/testing"

RSpec.describe Mankai::Workflows do
  include Mankai::Workflows::Testing::Matchers

  describe "notify(name, payload)" do
    it "publishes on pre-registered mankai.workflows.custom after commit and never again on replay" do
      bus = Dry::Monitor::Notifications.new(:test)
      custom_events = []
      wf = Class.new(Mankai::Workflows::Workflow) do
        signal :go
        def run
          notify("task.completed", {"task" => "charge"})
          wait_for(:go)
          "done"
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"notif" => wf}, notifications: bus)
      bus.subscribe(:"mankai.workflows.custom") { |e| custom_events << e.payload }

      env.start("notif", id: "notif-1").value!
      expect(custom_events.length).to eq(1)
      expect(custom_events.first[:name]).to eq("task.completed")
      expect(custom_events.first[:payload]).to eq({"task" => "charge"})
      expect(custom_events.first[:workflow_id]).to eq("notif-1")

      # Signal causes replay -> must NOT emit custom notification again
      env.signal("notif-1", :go, "ok").value!
      expect(custom_events.length).to eq(1)
      expect(env.history("notif-1").value!).to be_replayable_by(wf)
    end
  end

  describe "payload codec" do
    let(:xor_codec) do
      Class.new do
        def encode(bytes)
          "ENC:" + Base64.strict_encode64(bytes.reverse)
        end

        def decode(bytes)
          raise "bad prefix" unless bytes.start_with?("ENC:")

          Base64.strict_decode64(bytes.delete_prefix("ENC:")).reverse
        end
      end.new
    end

    it "stores only encoded ciphertext at rest while workflows see plaintext values" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run(secret:)
          res = activity!("activities.echo", secret: secret)
          {"echo" => res, "memo" => info.memo}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(workflows: {"enc" => wf}, codec: xor_codec)
      env.stub_activity("activities.echo") { |secret:| "seen:#{secret}" }

      handle = env.start("enc", id: "enc-1", memo: {"note" => "top_secret_memo"}, secret: "s3cr3t").value!
      desc = env.describe("enc-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"echo" => "seen:s3cr3t", "memo" => {"note" => "top_secret_memo"}})

      # Verify raw stored columns contain ONLY ciphertext, not plaintext
      raw_row = env.store.raw_run_row(handle.run_id)
      expect(raw_row[:input]).to start_with("ENC:")
      expect(raw_row[:input]).not_to include("s3cr3t")
      expect(raw_row[:memo]).to start_with("ENC:")
      expect(raw_row[:memo]).not_to include("top_secret_memo")
      expect(raw_row[:result]).to start_with("ENC:")
      expect(raw_row[:result]).not_to include("s3cr3t")
    end

    it "wraps codec adapter errors in CodecError preserving cause" do
      broken_codec = Class.new do
        def encode(_bytes)
          raise IOError, "kms unreachable"
        end

        def decode(bytes)
          bytes
        end
      end.new

      expect {
        Mankai::Workflows::Codec.encode(broken_codec, "hello")
      }.to raise_error(Mankai::Workflows::CodecError) do |err|
        expect(err.cause).to be_a(IOError)
        expect(err.cause.message).to eq("kms unreachable")
      end
    end
  end

  describe "interceptors" do
    it "propagates request_id metadata from client interceptor through workflow and activity interceptors" do
      seen_workflow_meta = []
      seen_activity_meta = []
      order = []

      client_int = lambda do |ctx, &blk|
        order << [:client, ctx.operation]
        expect(ctx).to be_frozen
        blk.call(ctx.with(metadata: ctx.metadata.merge("request_id" => "req_abc_123")))
      end

      workflow_int = lambda do |ctx, &blk|
        order << [:workflow, ctx.workflow_id]
        seen_workflow_meta << ctx.metadata["request_id"]
        blk.call(ctx)
      end

      activity_int = lambda do |ctx, &blk|
        order << [:activity, ctx.activity_key]
        seen_activity_meta << [ctx.activity_key, ctx.metadata["request_id"]]
        blk.call(ctx)
      end

      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          a = activity!("activities.one")
          b = activity!("activities.two")
          {"a" => a, "b" => b, "req" => info.metadata["request_id"]}
        end
      end

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"trace" => wf},
        client_interceptors: [client_int],
        workflow_interceptors: [workflow_int],
        activity_interceptors: [activity_int]
      )
      env.stub_activity("activities.one") { "1" }
      env.stub_activity("activities.two") { "2" }

      env.start("trace", id: "trace-1").value!
      desc = env.describe("trace-1").value!
      expect(desc.status).to eq(Mankai::Workflows::Status::COMPLETED)
      expect(desc.result).to eq({"a" => "1", "b" => "2", "req" => "req_abc_123"})
      expect(seen_workflow_meta).to all(eq("req_abc_123"))
      expect(seen_activity_meta).to eq([
        ["activities.one", "req_abc_123"],
        ["activities.two", "req_abc_123"]
      ])
    end
  end

  describe "memo and search attributes" do
    it "supports start memo/search_attributes, upsert_search_attributes, list(where:) with false/ranges/nil/UTC, and rejects undeclared keys" do
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run(stage: "done", active: true)
          upsert_search_attributes("stage" => stage, "active" => active)
          {"memo" => info.memo, "sa" => info.search_attributes}
        end
      end

      t1 = Time.utc(2026, 7, 1, 10, 0, 0)
      t2 = Time.utc(2026, 7, 2, 10, 0, 0)
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"sa" => wf},
        search_attributes: {
          "customer_id" => :string,
          "amount" => :integer,
          "stage" => :string,
          "active" => :boolean,
          "due_at" => :time
        }
      )

      env.start(
        "sa",
        id: "sa-1",
        memo: {"source" => "web"},
        search_attributes: {"customer_id" => "c1", "amount" => 50, "due_at" => t1},
        stage: "shipped",
        active: false
      ).value!
      env.start(
        "sa",
        id: "sa-2",
        search_attributes: {"customer_id" => "c2", "amount" => 200, "due_at" => t2},
        stage: "pending",
        active: true
      ).value!

      desc1 = env.describe("sa-1").value!
      expect(desc1.memo).to eq({"source" => "web"})
      expect(desc1.search_attributes["active"]).to be(false)
      expect(desc1.search_attributes["stage"]).to eq("shipped")

      # list(where:) with false boolean
      res_false = env.list(where: {"active" => false}).value!
      expect(res_false.items.map(&:workflow_id)).to eq(["sa-1"])

      # list(where:) with integer range
      res_range = env.list(where: {"amount" => 100..300}).value!
      expect(res_range.items.map(&:workflow_id)).to eq(["sa-2"])

      # list(where:) with UTC time range
      res_time = env.list(where: {"due_at" => t1..(t1 + 60)}).value!
      expect(res_time.items.map(&:workflow_id)).to eq(["sa-1"])

      # Undeclared key rejected at start and list
      bad_start = env.start("sa", id: "sa-bad", search_attributes: {"unknown_key" => "x"})
      expect(bad_start).to be_failure
      bad_list = env.list(where: {"unknown_key" => "x"})
      expect(bad_list).to be_failure
    end
  end

  describe "ProviderSource Phase 2 configuration validation" do
    def build_container
      container = Class.new(Dry::System::Container)
      wf = Class.new(Mankai::Workflows::Workflow) { def run = "ok" }
      container.register("workflows.ok", wf.new)
      container.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure do |config|
          config.backend = :memory
          config.library_jobs = Mankai::Workflows::LIBRARY_JOBS
        end
      end
      container.register_provider(:workflows, from: :mankai_workflows, source: :workflows) do
        configure do |config|
          config.workflows = {"ok" => "workflows.ok"}
          yield config
        end
      end
      container.start(:queue)
      container
    end

    it "rejects invalid codec, search_attributes, interceptors, and limits with ConfigurationError" do
      expect { build_container { |c| c.codec = Object.new }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.search_attributes = {"bad" => :unsupported} }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.client_interceptors = ["not-callable"] }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.workflow_interceptors = [123] }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.activity_interceptors = :bad }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.max_concurrent_futures = 0 }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.max_child_depth = -1 }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.max_continuations = 0 }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.max_carried_signals = 0 }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.continue_as_new_threshold = 0 }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
      expect { build_container { |c| c.max_update_wait = Float::NAN }.start(:workflows) }
        .to raise_error(Mankai::Workflows::ConfigurationError)
    end
  end
end
