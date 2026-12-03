# frozen_string_literal: true

module DemoApp
  module Jobs
    # Runs in the locale that was current when it was enqueued (config.capture_locale).
    class GreetInLocale < DemoApp::Job
      contract do
        required(:name).filled(:string)
      end

      include Deps["i18n", "repos.greeting_repo"]

      def call(name:)
        greeting_repo.create(message: "#{i18n.t("hello")}, #{name}!")
        Success()
      end
    end
  end
end
