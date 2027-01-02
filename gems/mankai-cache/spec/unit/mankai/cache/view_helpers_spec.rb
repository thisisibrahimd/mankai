# frozen_string_literal: true

RSpec.describe Mankai::Cache::ViewHelpers do
  # The view library marks strings safe with String#html_safe; this stands in for it.
  let(:safe_html) do
    Class.new(String) do
      def html_safe = self
      def html_safe? = true
    end
  end

  let(:cache) { Mankai::Cache.new }

  # Stands in for a view scope: helpers read the cache from `_context`.
  let(:scope_class) do
    Class.new do
      include Mankai::Cache::ViewHelpers

      attr_reader :_context

      def initialize(context)
        @_context = context
      end
    end
  end

  around do |example|
    defined_html_safe = !String.method_defined?(:html_safe)
    safe_class = safe_html
    String.define_method(:html_safe) { safe_class.new(self) } if defined_html_safe
    example.run
  ensure
    String.remove_method(:html_safe) if defined_html_safe
  end

  it "caches the block's output under views/, marked safe" do
    scope = scope_class.new(Struct.new(:cache).new(cache))
    renders = 0

    2.times do
      html = scope.cache(["book", 1]) do
        renders += 1
        safe_html.new("<p>Dune</p>")
      end
      expect(html).to eq("<p>Dune</p>")
      expect(html).to be_html_safe
    end

    expect(renders).to eq(1)
    expect(cache.read("views/book/1")).to eq("<p>Dune</p>")
    expect(cache.read("views/book/1").class).to be(String)
  end

  it "explains how to give the view context the cache" do
    scope = scope_class.new(Object.new)
    expect { scope.cache("a") { "x" } }.to raise_error(Mankai::Cache::ConfigurationError, /Deps\["cache"\]/)
  end
end
