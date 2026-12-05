# frozen_string_literal: true

require "securerandom"

module DemoApp
  module Actions
    module Chat
      # Demo-only sign-in: every visitor gets a random id in their session.
      class Show < DemoApp::Action
        def handle(request, response)
          request.session[:user_id] ||= SecureRandom.hex(6)
          response[:user_id] = request.session[:user_id]
        end
      end
    end
  end
end
