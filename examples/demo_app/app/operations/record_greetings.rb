# frozen_string_literal: true

module DemoApp
  module Operations
    # Records a batch of greetings atomically. Returns Failure([:blank_name, batch]) instead of
    # raising when any name is blank.
    class RecordGreetings < DemoApp::Operation
      include Deps["repos.greeting_repo"]

      def call(batch:, names:)
        step validate(batch, names)
        names.each { |name| greeting_repo.create(message: "Hello, #{name}! (#{batch})") }
        {"recorded" => names.size}
      end

      private

      def validate(batch, names)
        names.any? { |name| name.strip.empty? } ? Failure([:blank_name, batch]) : Success(names)
      end
    end
  end
end
