# frozen_string_literal: true

module Admin
  module Jobs
    class Import < Admin::Job
      config.queue = "default"

      contract do
        required(:name).filled(:string)
      end

      include Deps["operations.import"]

      def call(name:)
        import.call(name: name)
      end
    end
  end
end
