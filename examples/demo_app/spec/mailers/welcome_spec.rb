# frozen_string_literal: true

RSpec.describe DemoApp::Mailers::Welcome, :mailers do
  subject(:mailer) { described_class.new }

  # Inspect the delivered message to set expectations on its contents:
  #
  # expect(result.message.to).to eq(["recipient@example.com"])
  # expect(result.message.subject).to eq("Welcome")
  # expect(result.message.html_body).to include("...")

  xit "delivers" do
    result = mailer.deliver

    expect(result).to be_success
  end
end
