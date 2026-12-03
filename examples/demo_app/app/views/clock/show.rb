# frozen_string_literal: true

module DemoApp
  module Views
    module Clock
      class Show < DemoApp::View
        expose(:rendered_at) { Time.now.utc.strftime("%H:%M:%S.%L") }
      end
    end
  end
end
