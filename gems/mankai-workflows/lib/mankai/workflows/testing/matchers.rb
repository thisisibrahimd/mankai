# frozen_string_literal: true

module Mankai
  module Workflows
    module Testing
      # RSpec matcher (`be_replayable_by`) and Minitest assertion helper (`assert_replayable_by`)
      # for verifying workflow history replay compatibility.
      #
      # @api public
      # @since 0.1.0
      module Matchers
        # RSpec matcher checking that an exported history replays cleanly against `workflow`.
        #
        # @param workflow [Class<Workflow>, Workflow]
        # @param guard_calls [Boolean]
        # @param search_attributes [Hash{Symbol, String => Symbol}]
        # @return [ReplayMatcher]
        #
        # @api public
        # @since 0.1.0
        def be_replayable_by(workflow, guard_calls: false, search_attributes: {})
          ReplayMatcher.new(workflow, guard_calls: guard_calls, search_attributes: search_attributes)
        end

        # Minitest assertion verifying that `history` replays cleanly against `workflow`.
        #
        # @param history [String, Hash, Array<HistoryEvent, Hash>]
        # @param workflow [Class<Workflow>, Workflow]
        # @param message [String, nil]
        # @param guard_calls [Boolean]
        # @param search_attributes [Hash{Symbol, String => Symbol}]
        # @return [true]
        #
        # @api public
        # @since 0.1.0
        def assert_replayable_by(history, workflow, message = nil, guard_calls: false, search_attributes: {})
          result = Replay.call(history, workflow, guard_calls: guard_calls, search_attributes: search_attributes)
          return true if result.success?

          text = message || "Expected history to be replayable by #{workflow}, but failed: #{result.failure}"
          raise Minitest::Assertion, text if defined?(Minitest::Assertion)

          raise Error, text
        end

        # RSpec matcher object backing {#be_replayable_by}.
        #
        # @api private
        # @since 0.1.0
        class ReplayMatcher
          # @api private
          # @since 0.1.0
          def initialize(workflow, guard_calls: false, search_attributes: {})
            @workflow = workflow
            @guard_calls = guard_calls
            @search_attributes = search_attributes
            @result = nil
          end

          # @api private
          # @since 0.1.0
          def matches?(history)
            @result = Replay.call(
              history, @workflow, guard_calls: @guard_calls, search_attributes: @search_attributes
            )
            @result.success?
          end

          # @api private
          # @since 0.1.0
          def failure_message
            "expected history to be replayable by #{@workflow}, but failed: #{@result&.failure}"
          end

          # @api private
          # @since 0.1.0
          def failure_message_when_negated
            "expected history not to be replayable by #{@workflow}, but replay succeeded"
          end

          # @api private
          # @since 0.1.0
          def description
            "be replayable by #{@workflow}"
          end
        end
      end
    end
  end
end
