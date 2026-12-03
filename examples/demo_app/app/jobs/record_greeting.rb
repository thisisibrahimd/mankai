# frozen_string_literal: true

module DemoApp
  module Jobs
    class RecordGreeting < DemoApp::Job
      config.queue = "mailers"
      config.max_attempts = 3

      contract do
        required(:name).filled(:string)
      end

      include Deps["repos.greeting_repo"]

      def call(name:)
        return discard(:blank_name) if name.strip.empty?

        greeting_repo.create(message: "Hello, #{name}!")
        Success()
      end
    end
  end
end
