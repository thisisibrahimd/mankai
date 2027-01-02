# frozen_string_literal: true

RSpec.shared_examples "a mankai-workflows store" do
  let(:ids) { Mankai::Workflows::IDs.new }
  let(:base_time) { Time.utc(2026, 6, 1, 12, 0, 0) }

  def start_run(
    workflow_id: ids.generate_workflow_id,
    run_id: ids.generate_run_id,
    type: "onboarding",
    queue: "mankai-workflows",
    input: {"user_id" => 1},
    started_at: base_time,
    execution_deadline: nil,
    id_conflict: :fail,
    id_reuse: :allow
  )
    store.create_run(
      workflow_id: workflow_id,
      run_id: run_id,
      type: type,
      queue: queue,
      input: input,
      started_at: started_at,
      execution_deadline: execution_deadline,
      id_conflict: id_conflict,
      id_reuse: id_reuse
    )
  end

  it "implements every required store contract method" do
    expect(Mankai::Workflows::Store.missing_methods(store)).to eq([])
  end

  it "creates a run with seq 1 WorkflowStarted and enforces open-run uniqueness" do
    first = start_run(workflow_id: "order-1")
    expect(first).to be_success
    run = first.value!
    expect(run.status).to eq(Mankai::Workflows::Status::PENDING)
    expect(run.history_length).to eq(1)

    events = store.load_events(run.run_id)
    expect(events.map(&:seq)).to eq([1])
    expect(events.map(&:type)).to eq([Mankai::Workflows::Engine::Events::WORKFLOW_STARTED])

    duplicate = start_run(workflow_id: "order-1", id_conflict: :fail)
    expect(duplicate).to eq(Dry::Monads::Failure[:already_started, run.run_id])

    existing = start_run(workflow_id: "order-1", id_conflict: :use_existing)
    expect(existing).to be_success
    expect(existing.value!.run_id).to eq(run.run_id)
  end

  it "enforces id_reuse policies after a run closes" do
    first = start_run(workflow_id: "report-1").value!
    store.update_run(
      first.run_id,
      status: Mankai::Workflows::Status::COMPLETED,
      close_reason: "completed",
      result: {"ok" => true},
      closed_at: base_time + 10,
      updated_at: base_time + 10
    )

    expect(store.find_open_run("report-1")).to be_nil
    expect(start_run(workflow_id: "report-1", id_reuse: :reject)).to eq(Dry::Monads::Failure(:id_reuse_rejected))
    expect(start_run(workflow_id: "report-1", id_reuse: :allow_if_faulted)).to eq(
      Dry::Monads::Failure(:id_reuse_rejected)
    )

    reused = start_run(workflow_id: "report-1", id_reuse: :allow)
    expect(reused).to be_success
    expect(reused.value!.run_id).not_to eq(first.run_id)

    store.update_run(
      reused.value!.run_id,
      status: Mankai::Workflows::Status::FAULTED,
      close_reason: "faulted",
      error: Mankai::Workflows::Problem.runtime(detail: "boom"),
      closed_at: base_time + 20,
      updated_at: base_time + 20
    )

    expect(start_run(workflow_id: "report-1", id_reuse: :allow_if_faulted)).to be_success
  end

  it "appends consecutive history events and tracks history_length" do
    run = start_run(workflow_id: "wf-hist").value!
    appended = store.append_events(
      run.run_id,
      [
        {
          type: Mankai::Workflows::Engine::Events::ACTIVITY_SCHEDULED,
          data: {"key" => "activities.a"},
          recorded_at: base_time + 1
        },
        {
          type: Mankai::Workflows::Engine::Events::ACTIVITY_COMPLETED,
          data: {"scheduled_seq" => 2, "result" => 1},
          recorded_at: base_time + 2
        }
      ]
    )

    expect(appended.map(&:seq)).to eq([2, 3])
    expect(store.find_run(run.run_id).history_length).to eq(3)
    expect(store.load_events(run.run_id).map(&:seq)).to eq([1, 2, 3])
  end

  it "fences activity attempts and cancels pending activities on close" do
    run = start_run(workflow_id: "wf-act").value!
    store.create_activity(
      run_id: run.run_id,
      seq: 2,
      key: "activities.charge",
      queue: "default",
      retry_policy: Mankai::Workflows::RetryPolicy.new(max_attempts: 3).to_h,
      timeouts: Mankai::Workflows::Timeouts.new.to_h,
      scheduled_at: base_time
    )

    expect(store.open_activities?(run.run_id)).to be(true)
    expect(store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 2, started_at: base_time)).to be_nil

    claimed = store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: base_time + 1)
    expect(claimed.status).to eq("running")
    expect(store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: base_time + 2)).to be_nil

    expect(
      store.reschedule_activity_attempt(
        run_id: run.run_id,
        seq: 2,
        attempt: 1,
        next_attempt: 2,
        scheduled_at: base_time + 5,
        last_error: {"detail" => "retry"}
      )
    ).to be(true)

    stale_complete = store.complete_activity_attempt(
      run_id: run.run_id, seq: 2, attempt: 1, closed_at: base_time + 6
    )
    expect(stale_complete).to be(false)
    claimed2 = store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 2, started_at: base_time + 6)
    expect(claimed2.attempt).to eq(2)
    valid_complete = store.complete_activity_attempt(
      run_id: run.run_id, seq: 2, attempt: 2, closed_at: base_time + 7
    )
    expect(valid_complete).to be(true)
    expect(store.open_activities?(run.run_id)).to be(false)
  end

  it "tracks durable timers and prevents cancelled timers from firing" do
    run = start_run(workflow_id: "wf-timer").value!
    store.create_timer(run_id: run.run_id, seq: 2, fire_at: base_time + 60)
    store.create_timer(run_id: run.run_id, seq: 3, fire_at: base_time + 120)

    expect(store.fire_timer(run_id: run.run_id, seq: 2)).to be(true)
    expect(store.fire_timer(run_id: run.run_id, seq: 2)).to be(false)
    expect(store.cancel_timer(run_id: run.run_id, seq: 3)).to be(true)
    expect(store.fire_timer(run_id: run.run_id, seq: 3)).to be(false)
  end

  it "supports transaction rollback and fires after_commit only on commit" do
    fired = []

    store.transaction do
      start_run(workflow_id: "wf-tx-rollback")
      store.after_commit { fired << :rolled_back }
      raise Mankai::Workflows::Store::Rollback
    end

    expect(store.find_latest_run("wf-tx-rollback")).to be_nil
    expect(fired).to eq([])

    store.transaction do
      start_run(workflow_id: "wf-tx-commit")
      store.after_commit { fired << :committed }
    end

    expect(store.find_latest_run("wf-tx-commit")).not_to be_nil
    expect(fired).to eq([:committed])
  end

  it "lists runs newest-first with filters and stable run-id cursor pagination" do
    run_a = start_run(workflow_id: "list-a", run_id: ids.generate_run_id(time: base_time), type: "alpha").value!
    run_b = start_run(workflow_id: "list-b", run_id: ids.generate_run_id(time: base_time + 1), type: "alpha").value!
    run_c = start_run(workflow_id: "list-c", run_id: ids.generate_run_id(time: base_time + 2), type: "beta").value!

    page1 = store.list_runs(type: "alpha", limit: 1)
    expect(page1.items.map(&:run_id)).to eq([run_b.run_id])
    expect(page1.next_cursor).to eq(run_b.run_id)

    page2 = store.list_runs(type: "alpha", limit: 1, after: page1.next_cursor)
    expect(page2.items.map(&:run_id)).to eq([run_a.run_id])
    expect(page2.next_cursor).to be_nil

    beta = store.list_runs(type: "beta", limit: 10)
    expect(beta.items.map(&:run_id)).to eq([run_c.run_id])
  end

  it "deletes expired closed runs and their records without touching open runs" do
    old_run = start_run(workflow_id: "ret-old", run_id: ids.generate_run_id(time: base_time - 100)).value!
    store.upsert_search_attributes(
      run_id: old_run.run_id,
      attributes: {"tenant" => {"type" => "string", "value" => "acme"}}
    )
    store.create_or_find_update(
      run_id: old_run.run_id,
      update_id: ids.generate_update_id(time: base_time - 100),
      name: "ping",
      request_digest: "d" * 64,
      data: {},
      created_at: base_time - 100
    )
    store.update_run(
      old_run.run_id,
      status: Mankai::Workflows::Status::COMPLETED,
      close_reason: "completed",
      closed_at: base_time - 31 * 86_400,
      updated_at: base_time - 31 * 86_400
    )

    open_run = start_run(workflow_id: "ret-open", run_id: ids.generate_run_id(time: base_time - 50)).value!

    deleted = store.delete_expired_closed_runs(before: base_time - 30 * 86_400, batch_size: 10)
    expect(deleted).to eq(1)
    expect(store.find_run(old_run.run_id)).to be_nil
    expect(store.load_events(old_run.run_id)).to eq([])
    expect(store.load_search_attributes(run_id: old_run.run_id)).to eq({})
    expect(store.find_run(open_run.run_id)).not_to be_nil
  end

  it "supports suspension, held activities, and release on resume" do
    run = start_run(workflow_id: "wf-susp").value!
    store.create_activity(
      run_id: run.run_id,
      seq: 2,
      key: "activities.work",
      queue: "default",
      retry_policy: Mankai::Workflows::RetryPolicy.new.to_h,
      timeouts: Mankai::Workflows::Timeouts.new.to_h,
      scheduled_at: base_time
    )

    expect(store.suspended?(workflow_id: "wf-susp")).to be(false)
    suspended = store.set_suspended(
      workflow_id: "wf-susp",
      suspended: true,
      status: Mankai::Workflows::Status::SUSPENDED,
      updated_at: base_time + 1
    )
    expect(suspended.status).to eq(Mankai::Workflows::Status::SUSPENDED)
    expect(store.suspended?(workflow_id: "wf-susp")).to be(true)

    expect(store.hold_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1)).to be(true)
    expect(store.find_activity(run_id: run.run_id, seq: 2).status).to eq("held")

    released = store.release_held_activities(run_id: run.run_id)
    expect(released.map(&:seq)).to eq([2])
    expect(store.find_activity(run_id: run.run_id, seq: 2).status).to eq("scheduled")

    resumed = store.set_suspended(
      workflow_id: "wf-susp",
      suspended: false,
      status: Mankai::Workflows::Status::RUNNING,
      updated_at: base_time + 2
    )
    expect(resumed.status).to eq(Mankai::Workflows::Status::RUNNING)
    expect(store.suspended?(workflow_id: "wf-susp")).to be(false)
  end

  it "records heartbeats with UTC timestamps, cancel_requested, and async token digests" do
    run = start_run(workflow_id: "wf-hb").value!
    store.create_activity(
      run_id: run.run_id,
      seq: 2,
      key: "activities.export",
      queue: "default",
      retry_policy: Mankai::Workflows::RetryPolicy.new.to_h,
      timeouts: Mankai::Workflows::Timeouts.new(heartbeat: 30).to_h,
      scheduled_at: base_time
    )
    store.claim_activity_attempt(run_id: run.run_id, seq: 2, attempt: 1, started_at: base_time + 1)

    hb_res = store.record_activity_heartbeat(
      run_id: run.run_id,
      seq: 2,
      attempt: 1,
      heartbeat_at: base_time + 5,
      details: {"row" => 100}
    )
    expect(hb_res[:ok]).to be(true)
    expect(hb_res[:cancel_requested]).to be(false)

    act = store.find_activity(run_id: run.run_id, seq: 2)
    expect(act.heartbeat_details).to eq({"row" => 100})
    expect(act.heartbeat_at).to be_utc

    expect(store.cancel_activity_attempt(run_id: run.run_id, seq: 2, closed_at: base_time + 5)).to be(true)
    hb_after_cancel = store.record_activity_heartbeat(
      run_id: run.run_id,
      seq: 2,
      attempt: 1,
      heartbeat_at: base_time + 6,
      details: {"row" => 101}
    )
    expect(hb_after_cancel[:cancel_requested]).to be(true)

    digest = "a" * 64
    expect(store.set_activity_completion_token(run_id: run.run_id, seq: 2, attempt: 1,
      token_digest: digest)).to be(true)
    found_run, found_act = store.find_activity_by_token_digest(token_digest: digest)
    expect(found_run.run_id).to eq(run.run_id)
    expect(found_act.seq).to eq(2)
    expect(found_act.token_digest).to eq(digest)
  end

  it "tracks idempotent updates with conflict checks and durable replies" do
    run = start_run(workflow_id: "wf-upd").value!
    upd_id = ids.generate_update_id(time: base_time)
    digest1 = "1" * 64
    digest2 = "2" * 64

    outcome, rec = store.create_or_find_update(
      run_id: run.run_id,
      update_id: upd_id,
      name: "add_item",
      request_digest: digest1,
      data: {"qty" => 2},
      created_at: base_time + 1
    )
    expect(outcome).to eq(:created)
    expect(rec.status).to eq("accepted")
    expect(rec.created_at).to be_utc

    same_outcome, same_rec = store.create_or_find_update(
      run_id: run.run_id,
      update_id: upd_id,
      name: "add_item",
      request_digest: digest1,
      data: {"qty" => 2},
      created_at: base_time + 2
    )
    expect(same_outcome).to eq(:existing)
    expect(same_rec.update_id).to eq(upd_id)

    conflict_outcome, _rec = store.create_or_find_update(
      run_id: run.run_id,
      update_id: upd_id,
      name: "add_item",
      request_digest: digest2,
      data: {"qty" => 9},
      created_at: base_time + 3
    )
    expect(conflict_outcome).to eq(:conflict)

    completed = store.complete_update(
      run_id: run.run_id,
      update_id: upd_id,
      status: "completed",
      reply: {"total" => 2},
      updated_at: base_time + 4
    )
    expect(completed).not_to be_nil
    fetched = store.find_update(update_id: upd_id)
    expect(fetched.status).to eq("completed")
    expect(fetched.reply).to eq({"total" => 2})
  end

  it "tracks open children and atomically continues a run as new" do
    parent = start_run(workflow_id: "wf-parent").value!
    child = store.create_run(
      workflow_id: "wf-child-1",
      run_id: ids.generate_run_id(time: base_time + 1),
      type: "child",
      queue: "mankai-workflows",
      input: {},
      started_at: base_time + 1,
      parent_run_id: parent.run_id,
      parent_workflow_id: parent.workflow_id,
      parent_seq: 2,
      parent_close_policy: "terminate",
      child_depth: 1
    ).value!

    expect(store.find_open_children(parent_run_id: parent.run_id).map(&:workflow_id)).to eq(["wf-child-1"])
    expect(child.child_depth).to eq(1)
    expect(child.parent_close_policy).to eq("terminate")

    new_run_id = ids.generate_run_id(time: base_time + 5)
    continued = store.continue_run_as_new(
      old_run_id: parent.run_id,
      workflow_id: parent.workflow_id,
      new_run_id: new_run_id,
      type: parent.type,
      queue: parent.queue,
      input: {"cursor" => 10},
      memo: {"origin" => "batch"},
      search_attributes: {"active" => {"type" => "boolean", "value" => false}},
      continuation_count: 1,
      child_depth: 0,
      carried_events: [
        {
          type: Mankai::Workflows::Engine::Events::SIGNAL_RECEIVED,
          data: {"signal_id" => "sig_1", "name" => "ping", "data" => {"n" => 1}},
          recorded_at: base_time + 2
        }
      ],
      started_at: base_time + 5
    )

    expect(store.find_run(parent.run_id).close_reason).to eq("continued_as_new")
    expect(continued.run_id).to eq(new_run_id)
    expect(continued.continuation_count).to eq(1)
    expect(continued.memo).to eq({"origin" => "batch"})
    expect(continued.search_attributes).to eq({"active" => false})
    expect(store.find_open_run(parent.workflow_id).run_id).to eq(new_run_id)
    expect(store.load_events(new_run_id).map(&:type)).to eq([
      Mankai::Workflows::Engine::Events::WORKFLOW_STARTED,
      Mankai::Workflows::Engine::Events::SIGNAL_RECEIVED
    ])
  end

  it "stores memo and typed search attributes and filters list_runs including false, nil deletion, and UTC times" do
    run_a = store.create_run(
      workflow_id: "search-a",
      run_id: ids.generate_run_id(time: base_time),
      type: "order",
      queue: "mankai-workflows",
      input: {},
      memo: {"note" => "vip"},
      started_at: base_time
    ).value!
    run_b = store.create_run(
      workflow_id: "search-b",
      run_id: ids.generate_run_id(time: base_time + 1),
      type: "order",
      queue: "mankai-workflows",
      input: {},
      started_at: base_time + 1
    ).value!

    t_a = Time.utc(2026, 7, 1, 10, 0, 0)
    t_b = Time.utc(2026, 7, 2, 10, 0, 0)
    store.upsert_search_attributes(
      run_id: run_a.run_id,
      attributes: {
        "customer_id" => {"type" => "string", "value" => "c1"},
        "amount" => {"type" => "integer", "value" => 100},
        "priority" => {"type" => "boolean", "value" => false},
        "due_at" => {"type" => "time", "value" => t_a}
      }
    )
    store.upsert_search_attributes(
      run_id: run_b.run_id,
      attributes: {
        "customer_id" => {"type" => "string", "value" => "c2"},
        "amount" => {"type" => "integer", "value" => 250},
        "priority" => {"type" => "boolean", "value" => true},
        "due_at" => {"type" => "time", "value" => t_b}
      }
    )

    expect(store.find_run(run_a.run_id).memo).to eq({"note" => "vip"})
    attrs_a = store.load_search_attributes(run_id: run_a.run_id)
    expect(attrs_a["priority"]).to be(false)
    expect(attrs_a["due_at"]).to be_utc

    decls = {"customer_id" => :string, "amount" => :integer, "priority" => :boolean, "due_at" => :time}
    false_filters = Mankai::Workflows::SearchAttributes.parse_filters({"priority" => false}, decls).value!
    expect(store.list_runs(filters: false_filters, limit: 10).items.map(&:workflow_id)).to eq(["search-a"])

    range_filters = Mankai::Workflows::SearchAttributes.parse_filters({"amount" => 150..300}, decls).value!
    expect(store.list_runs(filters: range_filters, limit: 10).items.map(&:workflow_id)).to eq(["search-b"])

    time_filters = Mankai::Workflows::SearchAttributes.parse_filters({"due_at" => t_a..(t_a + 3600)}, decls).value!
    expect(store.list_runs(filters: time_filters, limit: 10).items.map(&:workflow_id)).to eq(["search-a"])

    store.upsert_search_attributes(run_id: run_a.run_id,
      attributes: {"customer_id" => {"type" => "string", "value" => nil}})
    expect(store.load_search_attributes(run_id: run_a.run_id)).not_to have_key("customer_id")
  end
end
