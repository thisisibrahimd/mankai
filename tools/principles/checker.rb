# frozen_string_literal: true

require_relative "checks/gemspec_checks"
require_relative "checks/docs_and_repo_checks"
require_relative "checks/demo_app_checks"
require_relative "baseline"

module Mankai
  module Principles
    # One cross-file principle check failure with stable baseline ID.
    Violation = Data.define(:id, :principle, :message)

    # Runs all deterministic cross-file checks enforcing PRINCIPLES.md.
    class Checker
      def initialize(root)
        @root = root
      end

      def call
        [
          Checks::GemspecChecks.new(@root),
          Checks::DocsAndRepoChecks.new(@root),
          Checks::DemoAppChecks.new(@root)
        ].flat_map(&:call).sort_by { |violation| [violation.principle, violation.id] }
      end
    end
  end
end
