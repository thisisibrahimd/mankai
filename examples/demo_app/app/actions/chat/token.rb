# frozen_string_literal: true

module DemoApp
  module Actions
    module Chat
      # Issues a short-lived socket token for the signed-in user. The browser client calls this
      # before every connect and reconnect.
      class Token < DemoApp::Action
        include Deps["sockets.tokens"]

        def handle(request, response)
          user_id = request.session[:user_id]
          halt 401 unless user_id

          response.headers["Cache-Control"] = "no-store"
          response.format = :txt
          response.body = tokens.issue(user_id, expires_in: 60)
        end
      end
    end
  end
end
