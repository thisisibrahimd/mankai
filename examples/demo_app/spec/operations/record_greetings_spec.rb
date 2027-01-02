# frozen_string_literal: true

RSpec.describe DemoApp::Operations::RecordGreetings do
  subject(:operation) { described_class.new(greeting_repo: greeting_repo) }

  let(:greeting_repo) { instance_double(DemoApp::Repos::GreetingRepo) }

  it "records each greeting and returns Success with the count" do
    created = []
    allow(greeting_repo).to receive(:create) { |**attrs| created << attrs[:message] }

    result = operation.call(batch: "b1", names: %w[Ada Bob])

    expect(result).to eq(Success({"recorded" => 2}))
    expect(created).to eq(["Hello, Ada! (b1)", "Hello, Bob! (b1)"])
  end

  it "returns Failure without writing when any name is blank" do
    allow(greeting_repo).to receive(:create)

    result = operation.call(batch: "b1", names: ["Ada", " "])

    expect(result).to eq(Failure([:blank_name, "b1"]))
    expect(greeting_repo).not_to have_received(:create)
  end
end
