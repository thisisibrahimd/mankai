# auto_register: false
# frozen_string_literal: true

require "mankai/workflows"

module DemoApp
  # Base class for this app's workflows (app/workflows/).
  class Workflow < Mankai::Workflows::Workflow
  end
end
