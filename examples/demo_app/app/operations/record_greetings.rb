# frozen_string_literal: true

module DemoApp
  module Operations
    # Records a batch of greetings atomically. Returns Failure([:blank_name, batch]) instead of
    # raising when any name is blank.
    class RecordGreetings < DemoApp::Operation
      include Deps["repos.greeting_repo"]

      def call(batch:, names:)
        return Failure([:blank_name, batch]) if names.any? { |name| name.strip.empty? }

        names.each { |name| greeting_repo.create(message: "Hello, #{name}! (#{batch})") }
        Success({"recorded" => names.size})
      end
    end
  end
end
