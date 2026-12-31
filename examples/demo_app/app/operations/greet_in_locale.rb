# frozen_string_literal: true

module DemoApp
  module Operations
    # Records a greeting localized with the current I18n locale.
    class GreetInLocale < DemoApp::Operation
      include Deps["i18n", "repos.greeting_repo"]

      def call(name:)
        Success(greeting_repo.create(message: "#{i18n.t("hello")}, #{name}!"))
      end
    end
  end
end
