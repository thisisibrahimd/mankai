# frozen_string_literal: true

RSpec.describe "Chat", type: :request do
  it "serves the page and the scripts it loads" do
    get "/chat"
    expect(last_response).to be_ok
    expect(last_response.body).to include(%(<script type="module" src="/js/chat.js">))

    get "/js/chat.js"
    expect(last_response).to be_ok
    get "/js/mankai-sockets.js"
    expect(last_response).to be_ok
    expect(last_response.body).to include("export function createConsumer")
  end

  it "issues a socket token only to a signed-in visitor" do
    get "/chat/token"
    expect(last_response.status).to eq(401)

    get "/chat"
    get "/chat/token"
    expect(last_response).to be_ok
    expect(last_response.headers["Cache-Control"]).to eq("no-store")
    expect(Hanami.app["sockets.tokens"].verify(last_response.body)).to be_success
  end

  it "answers a plain request to the socket endpoint with 426" do
    get "/sockets"
    expect(last_response.status).to eq(426)
  end
end
