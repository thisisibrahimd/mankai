# frozen_string_literal: true

RSpec.describe "loading mankai-jobs-sql" do
  it "eager loads every file with Zeitwerk" do
    expect { Mankai::Jobs::SQL.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
