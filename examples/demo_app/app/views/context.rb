# auto_register: false
# frozen_string_literal: true

module DemoApp
  module Views
    class Context < Hanami::View::Context
      # Define your view context here. See https://hanakai.org/learn/hanami/views/context/ for details.

      # For the `cache` template helper.
      include Deps["cache"]
    end
  end
end
