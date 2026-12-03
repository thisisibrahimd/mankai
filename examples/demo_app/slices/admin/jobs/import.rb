# frozen_string_literal: true

module Admin
  module Jobs
    class Import < Admin::Job
      config.queue = "default"

      contract do
        required(:name).filled(:string)
      end

      include Deps["repos.greeting_repo"]

      def call(name:)
        greeting_repo.create(message: "Imported #{name} (admin slice)")
        Success()
      end
    end
  end
end
