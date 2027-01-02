# frozen_string_literal: true

require "mankai/workflows/testing/store_examples"
require "mankai/workflows/testing/store_contract"

RSpec.describe Mankai::Workflows::Stores::Memory do
  let(:store) { described_class.new }

  it_behaves_like "a mankai-workflows store"

  it "passes the Minitest StoreContract module" do
    harness = Class.new do
      include Mankai::Workflows::Testing::StoreContract

      def build_store
        Mankai::Workflows::Stores::Memory.new
      end

      def assert(value, msg = nil)
        raise msg || "Expected truthy value" unless value
      end

      def refute(value, msg = nil)
        raise msg || "Expected falsy value" if value
      end

      def assert_equal(expected, actual)
        raise "Expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
      end

      def assert_nil(actual)
        raise "Expected nil, got #{actual.inspect}" unless actual.nil?
      end

      def refute_nil(actual)
        raise "Expected non-nil" if actual.nil?
      end
    end.new

    methods = Mankai::Workflows::Testing::StoreContract.public_instance_methods(false)
    expect(methods).not_to be_empty
    methods.each { |method_name| harness.public_send(method_name) }
  end

  it "never holds its internal mutex across after_commit callbacks" do
    ids = Mankai::Workflows::IDs.new
    t0 = Time.utc(2026, 6, 1, 12, 0, 0)
    read_in_callback = nil

    store.transaction do
      run = store.create_run(
        workflow_id: "lock-free-cb",
        run_id: ids.generate_run_id(time: t0),
        type: "order",
        queue: Mankai::Workflows::DEFAULT_QUEUE,
        input: {},
        started_at: t0
      ).value!

      store.after_commit do
        read_in_callback = store.find_run(run.run_id)
      end
    end

    expect(read_in_callback).not_to be_nil
    expect(read_in_callback.workflow_id).to eq("lock-free-cb")
  end
end
