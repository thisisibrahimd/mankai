# frozen_string_literal: true

module DemoApp
  module Jobs
    # Runs in the locale that was current when it was enqueued (config.capture_locale).
    class GreetInLocale < DemoApp::Job
      contract do
        required(:name).filled(:string)
      end

      include Deps["operations.greet_in_locale"]

      def call(name:)
        greet_in_locale.call(name: name)
      end
    end
  end
end
