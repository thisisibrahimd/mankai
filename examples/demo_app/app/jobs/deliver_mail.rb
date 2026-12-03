# frozen_string_literal: true

module DemoApp
  module Jobs
    # Delivers any of the app's mailers later:
    #   enqueuer.call("jobs.deliver_mail", {mailer: "mailers.welcome", input: {name:, email:}})
    class DeliverMail < Mankai::Jobs::MailerJob
      def initialize(mailers: DemoApp::App, **) = super
    end
  end
end
