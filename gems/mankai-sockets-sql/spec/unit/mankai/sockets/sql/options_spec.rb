# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Options do
  it "has the documented defaults" do
    options = described_class.call({})
    expect(options).to include(
      gateway: "db.gateway", table: :sockets_messages, polling_interval: 0.1,
      batch_size: 500, retention: 86_400, trim_every: 100, trim_batch_size: 200,
      trim: :thread, silence_polling: true, late_commit_window: 5.0
    )
  end

  it "accepts integer polling intervals" do
    expect(described_class.call(polling_interval: 1)[:polling_interval]).to eq(1.0)
  end

  it "accepts integer and float late commit windows" do
    expect(described_class.call(late_commit_window: 2)[:late_commit_window]).to eq(2.0)
    expect(described_class.call(late_commit_window: 0.5)[:late_commit_window]).to eq(0.5)
  end

  it "returns a frozen options hash" do
    expect(described_class.call({})).to be_frozen
  end

  it "rejects unknown and invalid options" do
    [{nope: 1}, {trim: :later}, {batch_size: 0}, {table: 42},
     {table: "bad;table"}, {table: "BadName"}, {table: "1bad"},
     {late_commit_window: 0}].each do |options|
      expect { described_class.call(options) }.to raise_error(Mankai::Sockets::ConfigurationError)
    end
  end
end
