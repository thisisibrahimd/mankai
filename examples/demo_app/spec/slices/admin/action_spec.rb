# frozen_string_literal: true

RSpec.describe Admin::Action do
  it "inherits from DemoApp::Action" do
    expect(described_class).to be < DemoApp::Action
  end
end
