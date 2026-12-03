# frozen_string_literal: true

module DemoApp
  module Jobs
    # Records several greetings at once: all of them, or (if any fails) none.
    #
    # `transactional` runs the job and marks it finished in one transaction on the app's
    # database, so the greetings and the job's completion commit together. `unique` keeps one
    # such job per batch pending, and `record_output` keeps what it returns.
    class RecordGreetings < DemoApp::Job
      config.transactional = true
      config.unique = {by: :batch}
      config.record_output = true

      contract do
        required(:batch).filled(:string)
        required(:names).array(:string)
      end

      include Deps["repos.greeting_repo"]

      def call(batch:, names:)
        names.each do |name|
          raise ArgumentError, "blank name in batch #{batch}" if name.strip.empty?

          greeting_repo.create(message: "Hello, #{name}! (#{batch})")
        end
        Success({"recorded" => names.size})
      end
    end
  end
end
