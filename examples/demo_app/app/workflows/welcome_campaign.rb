# frozen_string_literal: true

module DemoApp
  module Workflows
    # Composition workflow demonstrating concurrent fan-out to two thin activities
    # (both delegating to Dry::Operation), a validated synchronous update, and a child workflow.
    class WelcomeCampaign < DemoApp::Workflow
      input_schema do
        required(:name).filled(:string)
      end

      signal :finalize

      update :set_reviewer do
        schema do
          required(:reviewer).filled(:string)
        end

        validate do |data|
          reject!("reviewer cannot be blank") if data["reviewer"].strip.empty?
        end

        handle do |data|
          @reviewer = data["reviewer"]
          {"reviewer" => @reviewer}
        end
      end

      def initialize(*)
        super
        @reviewer = nil
      end

      def run(name:)
        @reviewer = nil
        primary = async { activity!("activities.record_welcome_greeting", name: name) }
        localized = async { activity!("activities.record_locale_greeting", name: "#{name} (i18n)") }
        primary_greeting, localized_greeting = wait_all(primary, localized)

        wait_for(:finalize)

        reviewer = @reviewer || "system"
        audit = child("audit_greeting", input: {name: "#{name} (reviewed by #{reviewer})"}).value!

        {
          "primary" => primary_greeting["message"],
          "localized" => localized_greeting["message"],
          "reviewer" => reviewer,
          "audit" => audit["audited"]
        }
      end
    end
  end
end
