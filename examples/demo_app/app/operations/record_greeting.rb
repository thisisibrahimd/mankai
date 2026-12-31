# frozen_string_literal: true

module DemoApp
  module Operations
    # Records a single greeting. Called by background jobs or actions.
    class RecordGreeting < DemoApp::Operation
      include Deps["repos.greeting_repo"]

      def call(name:)
        return Failure(:blank_name) if name.strip.empty?

        Success(greeting_repo.create(message: "Hello, #{name}!"))
      end
    end
  end
end
