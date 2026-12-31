# frozen_string_literal: true

module Admin
  module Operations
    # Imports a greeting in the admin slice.
    class Import < Admin::Operation
      include Deps["repos.greeting_repo"]

      def call(name:)
        Success(greeting_repo.create(message: "Imported #{name} (admin slice)"))
      end
    end
  end
end
