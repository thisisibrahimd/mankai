# frozen_string_literal: true

RSpec.describe "loading mankai-jobs" do
  it "eager loads every file with Zeitwerk" do
    expect { Mankai::Jobs.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
