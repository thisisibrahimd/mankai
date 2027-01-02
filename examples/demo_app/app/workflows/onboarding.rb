# frozen_string_literal: true

module DemoApp
  module Workflows
    # Durable user onboarding workflow demonstrating activities, signals, timers, queries, and
    # graceful cancellation.
    class Onboarding < DemoApp::Workflow
      input_schema do
        required(:name).filled(:string)
        required(:email).filled(:string)
        optional(:reminder_after).filled(:integer, gt?: 0)
      end

      signal :email_verified
      query :stage do
        @stage || "starting"
      end

      def run(name:, email:, reminder_after: 86_400)
        @stage = "welcoming"
        greeting = activity!("activities.record_welcome_greeting", name: name)
        activity!("activities.send_welcome_email", name: name, email: email)

        @stage = "awaiting_verification"
        verified = wait_for(:email_verified, timeout: reminder_after)
        unless verified
          @stage = "reminded"
          reminder = activity!("activities.record_welcome_greeting", name: "#{name} (reminder)")
          return {"status" => "reminded", "greeting" => greeting["message"], "reminder" => reminder["message"]}
        end

        @stage = "verified"
        {"status" => "verified", "greeting" => greeting["message"], "verified_by" => verified.data["by"]}
      end
    end
  end
end
