# Evolve workflows, compensate with sagas, and suspend runs

Use patching to evolve workflow code safely, `continue_as_new` to keep long-lived histories small,
`Saga` to undo prior steps on failure, and `suspend`/`resume` to pause runs during incidents.

## Evolve running workflows with `patched?` and `deprecate_patch`

Never alter the command order of an existing workflow while older runs are still open. Instead,
guard new branches with `patched?(patch_id)`:

```ruby
if patched?("v2-tax-service")
  activity!("activities.calculate_tax_v2", order_id: order_id)
else
  activity!("activities.calculate_tax_v1", order_id: order_id)
end
```

- New runs record a `MarkerRecorded` event for `"v2-tax-service"` and execute the new branch.
- Pre-patch histories without that marker replay through the `else` branch without triggering
  `NonDeterminismError`.

Once every pre-patch run has closed, remove the old branch and replace `patched?` with
`deprecate_patch`:

```ruby
deprecate_patch("v2-tax-service")
activity!("activities.calculate_tax_v2", order_id: order_id)
```

`deprecate_patch` replays post-patch histories cleanly while skipping marker emission for brand-new
runs. Test both pre-patch and post-patch exported fixtures with `be_replayable_by` before deploying.

## Roll long-lived histories with `continue_as_new`

Workflows that loop indefinitely (such as subscription billing or polling loops) should call
`continue_as_new` periodically to close the current run (`close_reason: "continued_as_new"`) and
start a fresh run with the same `workflow_id`, incremented `continuation_count`, preserved memo and
search attributes, and carried-over unconsumed signals:

```ruby
def run(cursor: nil)
  batch = activity!("activities.process_batch", cursor: cursor)
  return {"done" => true} if batch["next_cursor"].nil?

  if info.continue_as_new_suggested
    continue_as_new(cursor: batch["next_cursor"])
  end

  sleep(60)
  continue_as_new(cursor: batch["next_cursor"])
end
```

Configure limits in `config/providers/workflows.rb`:

- `config.continue_as_new_threshold` (default `5_000`): history length at which
  `info.continue_as_new_suggested` turns `true`.
- `config.max_continuations` (default `1_000`): caps chained continuations per workflow ID.
- `config.max_carried_signals` (default `1_000`): caps unconsumed signals carried into the new run.

## Undo completed steps with `Saga`

Use `saga` to register compensating actions as each forward step succeeds, then call `compensate`
if a later step fails or the workflow is cancelled. Compensations run in reverse order inside a
`shielded` block and collect errors without skipping earlier compensations:

```ruby
def run(order_id:)
  rollback = saga
  activity!("activities.reserve_stock", order_id: order_id)
  rollback.add { activity!("activities.release_stock", order_id: order_id) }

  charge = activity("activities.charge_card", order_id: order_id)
  if charge.failure?
    rollback.compensate
    return {"status" => "rolled_back"}
  end

  {"status" => "completed"}
rescue Mankai::Workflows::CancelledError
  rollback.compensate
  raise
end
```

Pass `parallel: true` to `rollback.compensate(parallel: true)` to run independent compensations
concurrently. `compensate` returns `Success(nil)` when all compensations succeed, or
`Failure(errors)` containing every error raised or returned.

## Pause and resume runs with `suspend` and `resume`

Suspend an open run during maintenance or incident investigation:

```ruby
workflows.suspend("order-42")
# Later:
workflows.resume("order-42")
```

Or from the CLI:

```bash
bundle exec hanami workflows suspend order-42
bundle exec hanami workflows resume order-42
```

While suspended:

- Workflow tasks exit without running workflow code.
- Incoming signals and fired timers are recorded durably and processed once resumed.
- Activities already running finish and record their results; queued activities are marked `held`
  and re-enqueued only when the run resumes.
- `mankai.workflows.workflow.suspended` and `mankai.workflows.workflow.resumed` notifications are
  published after commit (both registered up front in `ProviderSource#prepare`).
- Calling `suspend` or `resume` on a closed run returns `Failure(:closed)`.
