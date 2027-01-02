# frozen_string_literal: true

module DemoApp
  module Activities
    # Thin workflow activity delegating persistence to {DemoApp::Operations::RecordGreeting}.
    class RecordWelcomeGreeting < DemoApp::Activity
      include Deps["operations.record_greeting"]

      def call(name:)
        record_greeting.call(name: name).fmap do |greeting|
          greeting.to_h.slice(:id, :message).transform_keys(&:to_s)
        end
      end
    end
  end
end
