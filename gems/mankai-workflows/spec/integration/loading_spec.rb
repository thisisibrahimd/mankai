# frozen_string_literal: true

RSpec.describe "loading mankai-workflows" do
  it "eager loads every file" do
    expect { Mankai::Workflows.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
