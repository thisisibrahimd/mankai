# frozen_string_literal: true

module Mankai
  module Workflows
    module Testing
      # Minitest contract module verifying any store adapter implements the {Mankai::Workflows::Store}
      # contract. Include this module in a `Minitest::Test` subclass and define `#build_store`.
      #
      # @api public
      # @since 0.1.0
      module StoreContract
        # @api public
        # @since 0.1.0
        def test_implements_required_store_methods
          assert_equal [], Store.missing_methods(build_store)
        end

        # @api public
        # @since 0.1.0
        def test_create_run_enforces_open_run_uniqueness_and_id_reuse
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-order-1", t0).value!

          dup_fail = create_contract_run(store, "mt-order-1", t0 + 1, id_conflict: :fail)
          assert_equal [:already_started, run.run_id], dup_fail.failure

          dup_existing = create_contract_run(store, "mt-order-1", t0 + 2, id_conflict: :use_existing)
          assert_equal run.run_id, dup_existing.value!.run_id

          close_contract_run(store, run.run_id, t0 + 3)
          rejected = create_contract_run(store, "mt-order-1", t0 + 4, id_reuse: :reject)
          assert_equal :id_reuse_rejected, rejected.failure
        end

        # @api public
        # @since 0.1.0
        def test_transaction_rollback_and_after_commit
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          fired = []

          store.transaction do
            create_contract_run(store, "mt-tx-rb", t0)
            store.after_commit { fired << :rolled_back }
            raise Store::Rollback
          end

          assert_nil store.find_latest_run("mt-tx-rb")
          assert_equal [], fired

          store.transaction do
            create_contract_run(store, "mt-tx-ok", t0 + 1)
            store.after_commit { fired << :committed }
          end

          refute_nil store.find_latest_run("mt-tx-ok")
          assert_equal [:committed], fired
        end

        # @api public
        # @since 0.1.0
        def test_activity_fencing
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-act-fence", t0).value!

          store.create_activity(
            run_id: run.run_id, seq: 2, key: "activities.work", queue: "default",
            retry_policy: RetryPolicy.new(max_attempts: 2).to_h, timeouts: Timeouts.new.to_h, scheduled_at: t0
          )
          refute_nil store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: t0 + 1)
          assert_nil store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: t0 + 2)
          assert store.complete_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, closed_at: t0 + 3)
        end

        # @api public
        # @since 0.1.0
        def test_timer_cancellation
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-timer-cancel", t0).value!

          store.create_timer(run_id: run.run_id, seq: 2, fire_at: t0 + 10)
          assert store.cancel_timer(run_id: run.run_id, seq: 2)
          refute store.fire_timer(run_id: run.run_id, seq: 2)
        end

        # @api public
        # @since 0.1.0
        def test_delete_expired_closed_runs_preserves_open_runs
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          closed = create_contract_run(store, "mt-ret-closed", t0 - 10).value!
          close_contract_run(store, closed.run_id, t0 - 40 * 86_400)
          opened = create_contract_run(store, "mt-ret-open", t0 - 5).value!

          assert_equal 1, store.delete_expired_closed_runs(before: t0 - 30 * 86_400, batch_size: 10)
          assert_nil store.find_run(closed.run_id)
          refute_nil store.find_run(opened.run_id)
        end

        # @api public
        # @since 0.1.0
        def test_suspension_flag
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          create_contract_run(store, "mt-p2-susp", t0).value!

          store.set_suspended(workflow_id: "mt-p2-susp", suspended: true, status: Status::SUSPENDED, updated_at: t0 + 1)
          assert store.suspended?(workflow_id: "mt-p2-susp")
          store.set_suspended(workflow_id: "mt-p2-susp", suspended: false, status: Status::RUNNING, updated_at: t0 + 2)
          refute store.suspended?(workflow_id: "mt-p2-susp")
        end

        # @api public
        # @since 0.1.0
        def test_activity_heartbeats
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-p2-hb", t0).value!

          store.create_activity(
            run_id: run.run_id, seq: 2, key: "activities.work", queue: "default",
            retry_policy: RetryPolicy.new.to_h, timeouts: Timeouts.new.to_h, scheduled_at: t0
          )
          store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: t0 + 1)
          hb = store.record_activity_heartbeat(
            run_id: run.run_id, seq: 2, attempt: 1, heartbeat_at: t0 + 2, details: {"step" => 1}
          )
          assert hb[:ok]
        end

        # @api public
        # @since 0.1.0
        def test_activity_completion_tokens
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-p2-tok", t0).value!

          store.create_activity(
            run_id: run.run_id, seq: 2, key: "activities.work", queue: "default",
            retry_policy: RetryPolicy.new.to_h, timeouts: Timeouts.new.to_h, scheduled_at: t0
          )
          store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: t0 + 1)
          digest = "b" * 64
          assert store.set_activity_completion_token(run_id: run.run_id, seq: 2, attempt: 1, token_digest: digest)
          found_run, _found_act = store.find_activity_by_token_digest(token_digest: digest)
          assert_equal run.run_id, found_run.run_id
        end

        # @api public
        # @since 0.1.0
        def test_update_lifecycle
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-p2-upd", t0).value!

          upd_id = IDs.new.generate_update_id(time: t0)
          outcome, _rec = store.create_or_find_update(
            run_id: run.run_id, update_id: upd_id, name: "ping",
            request_digest: "c" * 64, data: {}, created_at: t0 + 3
          )
          assert_equal :created, outcome
          refute_nil store.complete_update(
            run_id: run.run_id, update_id: upd_id, status: "completed", reply: {"ok" => true}, updated_at: t0 + 4
          )
          assert_equal({"ok" => true}, store.find_update(update_id: upd_id).reply)
        end

        # @api public
        # @since 0.1.0
        def test_search_attribute_filtering
          store = build_store
          t0 = Time.utc(2026, 6, 1, 12, 0, 0)
          run = create_contract_run(store, "mt-p2-sa", t0).value!

          store.upsert_search_attributes(
            run_id: run.run_id, attributes: {"flag" => {"type" => "boolean", "value" => false}}
          )
          filters = SearchAttributes.parse_filters({"flag" => false}, {"flag" => :boolean}).value!
          assert_equal ["mt-p2-sa"], store.list_runs(filters: filters, limit: 10).items.map(&:workflow_id)
        end

        private

        # @api private
        # @since 0.1.0
        def create_contract_run(store, workflow_id, time, id_conflict: :fail, id_reuse: :allow)
          store.create_run(
            workflow_id: workflow_id,
            run_id: IDs.new.generate_run_id(time: time),
            type: "order",
            queue: DEFAULT_QUEUE,
            input: {},
            started_at: time,
            id_conflict: id_conflict,
            id_reuse: id_reuse
          )
        end

        # @api private
        # @since 0.1.0
        def close_contract_run(store, run_id, closed_at)
          store.update_run(
            run_id,
            status: Status::COMPLETED,
            close_reason: "completed",
            closed_at: closed_at,
            updated_at: closed_at
          )
        end
      end
    end
  end
end
