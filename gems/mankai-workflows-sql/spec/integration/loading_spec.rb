# frozen_string_literal: true

RSpec.describe "loading mankai-workflows-sql" do
  it "eager loads every file" do
    expect { Mankai::Workflows::SQL.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
