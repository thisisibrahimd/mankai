# frozen_string_literal: true

module DemoApp
  class Routes < Hanami::Routes
    # Add your routes here. See https://hanakai.org/learn/hanami/routing/ for details.
    get "/clock", to: "clock.show"
    get "/chat", to: "chat.show"
    get "/chat/token", to: "chat.token"
    mount Hanami.app["sockets.endpoint"], at: "/sockets"

    slice :admin, at: "/admin" do
    end
  end
end
