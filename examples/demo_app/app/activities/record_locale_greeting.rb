# frozen_string_literal: true

module DemoApp
  module Activities
    # Thin workflow activity delegating localized greeting persistence to
    # {DemoApp::Operations::GreetInLocale}.
    class RecordLocaleGreeting < DemoApp::Activity
      include Deps["operations.greet_in_locale"]

      def call(name:)
        greet_in_locale.call(name: name).fmap do |greeting|
          greeting.to_h.slice(:id, :message).transform_keys(&:to_s)
        end
      end
    end
  end
end
