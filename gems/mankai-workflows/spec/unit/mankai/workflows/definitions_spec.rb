# frozen_string_literal: true

RSpec.describe "Workflow and Activity definitions" do
  describe Mankai::Workflows::Workflow do
    it "inherits settings, input schema, signals, and queries across subclasses without leaking back" do
      base = Class.new(described_class) do
        config.queue = "base-workflows"
        config.execution_timeout = 3600
        config.task_priority = -20

        input_schema do
          required(:user_id).filled(:integer)
        end

        signal :ping
        query :status do
          "base"
        end
      end

      child = Class.new(base) do
        config.queue = "billing-workflows"

        signal :approved do
          required(:by).filled(:string)
        end

        query :total do
          42
        end
      end

      expect(base.config.queue).to eq("base-workflows")
      expect(child.config.queue).to eq("billing-workflows")
      expect(child.config.execution_timeout).to eq(3600)
      expect(child.config.task_priority).to eq(-20)
      expect(child.input_schema).to eq(base.input_schema)
      expect(child.declared_signal?(:ping)).to be(true)
      expect(child.declared_signal?(:approved)).to be(true)
      expect(base.declared_signal?(:approved)).to be(false)
      expect(child.declared_query?(:status)).to be(true)
      expect(child.declared_query?(:total)).to be(true)
      expect(base.declared_query?(:total)).to be(false)
    end

    it "validates input with dry-schema checking key presence for false and nil" do
      wf = Class.new(described_class) do
        input_schema do
          required(:user_id).filled(:integer)
          required(:notify).filled(:bool)
          required(:note).maybe(:string)
        end
      end

      expect(wf.validate_input({user_id: 7, notify: false, note: nil})).to eq(
        Dry::Monads::Success({"user_id" => 7, "notify" => false, "note" => nil})
      )

      invalid = wf.validate_input({user_id: "x", notify: false, note: nil})
      expect(invalid).to be_failure
      expect(invalid.failure.first).to eq(:invalid_input)
      expect(invalid.failure.last).to have_key(:user_id)

      missing_bool = wf.validate_input({user_id: 7, note: nil})
      expect(missing_bool).to be_failure
      expect(missing_bool.failure.last).to have_key(:notify)

      non_hash = wf.validate_input("not-a-hash")
      expect(non_hash).to be_failure
      expect(non_hash.failure.first).to eq(:invalid_input)
    end

    it "validates signal declarations and schemas" do
      wf = Class.new(described_class) do
        signal :approved do
          required(:approver).filled(:string)
          required(:force).filled(:bool)
        end
        signal :ping
      end

      expect(wf.validate_signal_data(:unknown, {})).to eq(Dry::Monads::Failure(:unknown_signal))
      expect(wf.validate_signal_data(:approved, {approver: "ada", force: false})).to eq(
        Dry::Monads::Success({"approver" => "ada", "force" => false})
      )

      bad = wf.validate_signal_data(:approved, {approver: 123})
      expect(bad).to be_failure
      expect(bad.failure.first).to eq(:invalid_data)

      expect(wf.validate_signal_data(:ping, {ok: true})).to eq(Dry::Monads::Success({"ok" => true}))
      expect(wf.validate_signal_data(:ping, nil)).to eq(Dry::Monads::Success(nil))
    end
  end

  describe Mankai::Workflows::Activity do
    it "defaults queue to 'default' and supports inheritable settings" do
      base = Class.new(described_class) do
        retry_policy backoff: :linear, delay: 2, max_attempts: 3
        timeouts schedule_to_close: 60
        config.transactional = true
      end
      child = Class.new(base) do
        config.queue = "gpu"
      end

      expect(base.config.queue).to eq("default")
      expect(child.config.queue).to eq("gpu")
      expect(child.retry_policy.max_attempts).to eq(3)
      expect(child.timeouts.schedule_to_close).to eq(60.0)
      expect(child.config.transactional).to be(true)
    end
  end

  describe Mankai::Workflows::Values do
    it "accepts JSON-safe values including acyclic shared DAGs" do
      shared = {"x" => 1}
      dag = [shared, shared, {nested: shared}]
      result = described_class.validate_and_normalize(dag)

      expect(result).to be_success
      expect(result.value!).to eq([{"x" => 1}, {"x" => 1}, {"nested" => {"x" => 1}}])
    end

    it "rejects non-JSON objects, circular references, excessive depth, non-finite floats, and bad encodings" do
      expect(described_class.validate_and_normalize({at: Time.now}, label: "args").failure.type).to eq("validation")
      expect(described_class.validate_and_normalize({at: Time.now}, label: "args").failure.detail).to include("args.at")

      cyclic = []
      cyclic << cyclic
      expect(described_class.validate_and_normalize(cyclic).failure.detail).to include("circular")

      deep = 1
      70.times { deep = [deep] }
      expect(described_class.validate_and_normalize(deep).failure.detail).to include("depth")

      expect(described_class.validate_and_normalize(Float::NAN).failure.detail).to include("non-finite")
      expect(described_class.validate_and_normalize(Float::INFINITY).failure.detail).to include("non-finite")

      bad_utf8 = (+"\xFF\xFE").force_encoding(Encoding::UTF_8)
      expect(described_class.validate_and_normalize(bad_utf8).failure.detail).to include("encoding")

      utf16 = "hello".encode(Encoding::UTF_16LE)
      expect(described_class.validate_and_normalize(utf16).failure.detail).to include("encoding")
    end
  end

  describe Mankai::Workflows::Registry do
    let(:workflow_class) do
      Class.new(Mankai::Workflows::Workflow) do
        def run(name:)
          {greeting: "hi #{name}"}
        end
      end
    end

    let(:activity_class) do
      Class.new(Mankai::Workflows::Activity) do
        def call(x:)
          x + 1
        end
      end
    end

    it "validates the workflows map lazily without resolving components at boot" do
      resolved = false
      wf_class = workflow_class
      container = Object.new
      container.define_singleton_method(:key?) { |k| k == "workflows.onboarding" }
      container.define_singleton_method(:[]) do |k|
        resolved = true
        k == "workflows.onboarding" ? wf_class.new : nil
      end

      registry = described_class.new(workflows: {"onboarding" => "workflows.onboarding"}, container: container)
      expect(resolved).to be(false)

      expect(registry.resolve_workflow("billing")).to eq(Dry::Monads::Failure(:unknown_workflow))
      expect(registry.resolve_workflow("onboarding")).to be_success
      expect(resolved).to be(true)
    end

    it "raises ConfigurationError on invalid workflows map shape or missing keys" do
      container = {"workflows.ok" => workflow_class.new}

      expect {
        described_class.new(workflows: ["bad"], container: container)
      }.to raise_error(Mankai::Workflows::ConfigurationError, /Hash/)

      expect {
        described_class.new(workflows: {"" => "workflows.ok"}, container: container)
      }.to raise_error(Mankai::Workflows::ConfigurationError)

      expect {
        described_class.new(workflows: {"onboarding" => "workflows.missing"}, container: container)
      }.to raise_error(Mankai::Workflows::ConfigurationError, /onboarding.*workflows\.missing/)
    end

    it "raises ConfigurationError when a mapped workflow key resolves to a non-Workflow" do
      container = {"workflows.bad" => Object.new}
      registry = described_class.new(workflows: {"bad" => "workflows.bad"}, container: container)

      expect {
        registry.resolve_workflow("bad")
      }.to raise_error(Mankai::Workflows::ConfigurationError, /bad.*workflows\.bad/)
    end

    it "refuses activities outside the activities namespace or not subclassing Activity" do
      container = {
        "repos.user_repo" => Object.new,
        "activities.cleanup" => Object.new,
        "activities.charge" => activity_class.new
      }
      registry = described_class.new(workflows: {}, container: container)

      outside = registry.resolve_activity("repos.user_repo")
      expect(outside).to be_failure
      expect(outside.failure.type).to eq("configuration")
      expect(outside.failure.detail).to include("repos.user_repo")

      wrong_type = registry.resolve_activity("activities.cleanup")
      expect(wrong_type).to be_failure
      expect(wrong_type.failure.type).to eq("configuration")
      expect(wrong_type.failure.detail).to include("activities.cleanup")

      expect(registry.resolve_activity("activities.charge")).to be_success
    end
  end
end
