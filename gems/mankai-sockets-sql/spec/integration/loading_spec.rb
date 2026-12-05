# frozen_string_literal: true

RSpec.describe "loading mankai-sockets-sql" do
  it "eager loads every file" do
    expect { Mankai::Sockets::SQL.gem_loader.eager_load(force: true) }.not_to raise_error
  end
end
