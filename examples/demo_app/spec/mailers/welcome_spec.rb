# frozen_string_literal: true

RSpec.describe DemoApp::Mailers::Welcome, :mailers do
  subject(:mailer) { described_class.new }

  it "delivers a welcome email" do
    result = mailer.deliver(name: "Ada", email: "ada@demo.test")

    expect(result).to be_success
    expect(result.message.to).to eq(["ada@demo.test"])
    expect(result.message.subject).to eq("Welcome, Ada!")
    expect(result.message.text_body).to include("Welcome aboard, Ada!")
  end
end
