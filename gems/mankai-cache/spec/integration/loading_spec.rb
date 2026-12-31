# frozen_string_literal: true

RSpec.describe "loading mankai-cache" do
  it "eager loads every file with Zeitwerk" do
    expect { Mankai::Cache.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
