# frozen_string_literal: true

RSpec.describe "Clock", type: :request do
  before { Hanami.app["cache"].clear }

  it "caches part of the page" do
    allow(Time).to receive(:now).and_return(Time.utc(2026, 1, 1, 12, 0, 0))
    get "/clock"
    first = last_response.body[/Cached at ([\d:.]+)/, 1]
    expect(last_response.body).to include("&amp; kept for a minute")

    allow(Time).to receive(:now).and_return(Time.utc(2026, 1, 1, 12, 0, 1))
    get "/clock"
    expect(last_response.body[/Cached at ([\d:.]+)/, 1]).to eq(first)
    expect(last_response.body[/Rendered at ([\d:.]+)/, 1]).not_to eq(first)
  end
end
