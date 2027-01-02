# frozen_string_literal: true

module Mankai
  module Workflows
    # Storage contract implemented by {Stores::Memory}, `Mankai::Workflows::SQL::Store`, and
    # custom store adapters configured via `config.store`.
    #
    # Custom adapters do not need to inherit from this module; they only need to implement the
    # documented methods and pass the shared contract suite (`mankai/workflows/testing/store_examples`
    # or `mankai/workflows/testing/store_contract`).
    #
    # @api public
    # @since 0.1.0
    module Store
      # Raised inside {#transaction} to trigger a clean rollback without propagating an error.
      #
      # @api public
      # @since 0.1.0
      class Rollback < Error; end

      # Immutable record describing a scheduled or executed activity row.
      #
      # @api public
      # @since 0.1.0
      ActivityRecord = Data.define(
        :run_id,
        :seq,
        :key,
        :queue,
        :status,
        :attempt,
        :retry_policy,
        :timeouts,
        :first_scheduled_at,
        :scheduled_at,
        :started_at,
        :last_error,
        :closed_at
      )

      # Immutable record describing a durable timer row.
      #
      # @api public
      # @since 0.1.0
      TimerRecord = Data.define(:run_id, :seq, :fire_at, :status)

      # Methods required on any custom store adapter.
      #
      # @api public
      # @since 0.1.0
      REQUIRED_METHODS = %i[
        transaction
        after_commit
        create_run
        with_open_run_lock
        find_run
        find_latest_run
        find_open_run
        list_runs
        load_events
        append_events
        update_run
        create_activity
        find_activity
        claim_activity_attempt
        complete_activity_attempt
        reschedule_activity_attempt
        fail_activity_attempt
        cancel_pending_activities
        open_activities?
        create_timer
        find_timer
        fire_timer
        cancel_timer
        cancel_active_timers
        delete_expired_closed_runs
      ].freeze

      # Checks that `adapter` responds to every method required by the store contract.
      #
      # @param adapter [Object]
      # @return [Array<Symbol>] list of missing method names (empty when compliant)
      #
      # @api public
      # @since 0.1.0
      def self.missing_methods(adapter)
        REQUIRED_METHODS.reject { |method_name| adapter.respond_to?(method_name) }
      end
    end
  end
end
