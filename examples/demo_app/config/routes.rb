# frozen_string_literal: true

module DemoApp
  class Routes < Hanami::Routes
    # Add your routes here. See https://hanakai.org/learn/hanami/routing/ for details.
    get "/clock", to: "clock.show"

    slice :admin, at: "/admin" do
    end
  end
end
