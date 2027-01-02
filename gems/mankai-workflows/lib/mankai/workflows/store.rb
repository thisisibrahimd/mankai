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
      # Sentinel distinguishing omitted optional fields from explicit `nil`.
      #
      # @api private
      # @since 0.1.0
      UNSET = Object.new.freeze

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
        :closed_at,
        :token_digest,
        :heartbeat_at,
        :heartbeat_details,
        :cancel_requested
      )

      # @api public
      # @since 0.1.0
      class ActivityRecord
        # @api public
        # @since 0.1.0
        def initialize(
          run_id:,
          seq:,
          key:,
          queue:,
          status:,
          attempt:,
          retry_policy:,
          timeouts:,
          first_scheduled_at:,
          scheduled_at:,
          started_at: nil,
          last_error: nil,
          closed_at: nil,
          token_digest: nil,
          heartbeat_at: nil,
          heartbeat_details: nil,
          cancel_requested: false
        )
          super
        end
      end

      # Immutable record describing a durable timer row.
      #
      # @api public
      # @since 0.1.0
      TimerRecord = Data.define(:run_id, :seq, :fire_at, :status)

      # Immutable record describing a durable workflow update row.
      #
      # @api public
      # @since 0.1.0
      UpdateRecord = Data.define(
        :run_id,
        :update_id,
        :name,
        :status,
        :request_digest,
        :data,
        :reply,
        :created_at,
        :updated_at
      )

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
        find_open_children
        list_runs
        load_events
        append_events
        update_run
        continue_run_as_new
        set_suspended
        suspended?
        create_activity
        find_activity
        find_activity_by_token_digest
        claim_activity_attempt
        hold_activity_attempt
        release_held_activities
        set_activity_completion_token
        record_activity_heartbeat
        complete_activity_attempt
        reschedule_activity_attempt
        fail_activity_attempt
        cancel_pending_activities
        cancel_activity_attempt
        open_activities?
        create_timer
        find_timer
        fire_timer
        cancel_timer
        cancel_active_timers
        create_or_find_update
        find_update
        complete_update
        upsert_search_attributes
        load_search_attributes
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
