# frozen_string_literal: true

require "mankai/cache/testing/store_contract"

RSpec.describe Mankai::Cache::Testing::StoreContract do
  let(:harness_class) do
    Class.new do
      include Mankai::Cache::Testing::StoreContract

      def cache_store
        @cache_store ||= Mankai::Cache::Stores::Memory.new
      end

      def assert_nil(value)
        raise "expected nil, got #{value.inspect}" unless value.nil?
      end

      def assert_equal(expected, actual)
        raise "expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
      end
    end
  end

  it "passes all contract test methods against the memory store" do
    methods = described_class.public_instance_methods(false).grep(/\Atest_/)
    expect(methods).not_to be_empty

    methods.each do |test_method|
      expect { harness_class.new.public_send(test_method) }.not_to raise_error
    end
  end
end
