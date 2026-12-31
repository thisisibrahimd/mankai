# frozen_string_literal: true

module DemoApp
  module Views
    module Clock
      class Show < DemoApp::View
        def initialize(clock: -> { Time.now.utc }, **)
          super(**)
          @clock = clock
        end

        expose(:rendered_at) { @clock.call.strftime("%H:%M:%S.%L") }
      end
    end
  end
end
