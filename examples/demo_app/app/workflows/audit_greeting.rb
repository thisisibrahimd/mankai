# frozen_string_literal: true

module DemoApp
  module Workflows
    # Child workflow recording an audit greeting for a completed welcome campaign.
    class AuditGreeting < DemoApp::Workflow
      input_schema do
        required(:name).filled(:string)
      end

      def run(name:)
        greeting = activity!("activities.record_welcome_greeting", name: name)
        {"audited" => greeting["message"]}
      end
    end
  end
end
