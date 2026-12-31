# frozen_string_literal: true

module DemoApp
  module Jobs
    class RecordGreeting < DemoApp::Job
      config.queue = "mailers"
      config.max_attempts = 3

      contract do
        required(:name).filled(:string)
      end

      discard_on :blank_name

      include Deps["operations.record_greeting"]

      def call(name:)
        record_greeting.call(name: name)
      end
    end
  end
end
