# frozen_string_literal: true

RSpec.describe "mankai-id eager loading" do
  it "eager-loads every file without errors" do
    expect { Mankai::ID.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
