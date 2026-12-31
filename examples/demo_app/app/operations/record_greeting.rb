# frozen_string_literal: true

module DemoApp
  module Operations
    # Records a single greeting. Called by background jobs or actions.
    class RecordGreeting < DemoApp::Operation
      include Deps["repos.greeting_repo"]

      def call(name:)
        valid_name = step validate(name)
        greeting_repo.create(message: "Hello, #{valid_name}!")
      end

      private

      def validate(name)
        name.strip.empty? ? Failure(:blank_name) : Success(name)
      end
    end
  end
end
