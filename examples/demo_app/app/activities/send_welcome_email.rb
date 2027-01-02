# frozen_string_literal: true

module DemoApp
  module Activities
    # Thin workflow activity delivering the welcome mailer.
    class SendWelcomeEmail < DemoApp::Activity
      include Deps["mailers.welcome"]

      def call(name:, email:)
        welcome.deliver(name: name, email: email)
        {"sent_to" => email}
      end
    end
  end
end
