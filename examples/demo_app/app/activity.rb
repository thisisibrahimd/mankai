# auto_register: false
# frozen_string_literal: true

require "mankai/workflows"

module DemoApp
  # Base class for this app's workflow activities (app/activities/).
  class Activity < Mankai::Workflows::Activity
  end
end
