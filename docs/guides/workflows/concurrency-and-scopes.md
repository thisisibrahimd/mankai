# Run work concurrently and scope cancellation

Workflows can run multiple activities, timers, child workflows, and signal waits concurrently inside
one workflow run while preserving deterministic replay.

## Fan out with `async`, `wait_all`, and `wait_any`

Use `async` to start concurrent branches as deterministic cooperative fibers, `wait_all` to wait
for every branch and collect results in submission order, and `wait_any` to race branches and
receive `[winner_future, winner_value]`:

```ruby
module MyApp
  module Workflows
    class FulfillOrder < MyApp::Workflow
      def run(order_id:)
        inventory = async { activity!("activities.reserve_inventory", order_id: order_id) }
        payment = async { activity!("activities.charge_payment", order_id: order_id) }

        reservation, charge = wait_all(inventory, payment)
        {"reservation" => reservation, "charge" => charge}
      end
    end
  end
end
```

To race an activity against a durable timer and cancel the loser:

```ruby
winner, value = wait_any(
  async { [:reply, activity!("activities.fetch_quote", order_id: order_id)] },
  async do
    sleep(30)
    [:timeout, nil]
  end,
  cancel_rest: true
)
```

### Concurrency cap

Each run enforces `config.max_concurrent_futures` (default `100`). Exceeding the limit faults the
run with a validation problem so a runaway loop cannot exhaust worker memory.

## Group and cancel work with `cancellation_scope`

`cancellation_scope` creates a child cancellation scope around everything started inside its block.
Cancelling that scope cancels pending activities, timers, and child workflows inside it without
cancelling sibling scopes or the parent workflow:

```ruby
cancellation_scope do |scope|
  export = async do
    activity!("activities.export_report", report_id: report_id)
  rescue Mankai::Workflows::CancelledError
    "cancelled"
  end

  if wait_for(:abort_export, timeout: 60)
    scope.cancel("operator_aborted")
  end

  export.value
end
```

## Time-limit workflow blocks with `with_timeout`

`with_timeout(seconds)` runs a block inside its own cancellation scope raced against a durable
timer. If the timer fires first, pending work inside the block is cancelled and
`Mankai::Workflows::TimeoutError` (`problem.type == "timeout"`, `problem.status == 408`) is raised.
If the block finishes first, the timer is cancelled automatically:

```ruby
begin
  with_timeout(300) do
    activity!("activities.verify_identity", user_id: user_id)
  end
rescue Mankai::Workflows::TimeoutError
  {"status" => "verification_timed_out"}
end
```

## Retry multi-step workflow blocks with `retrying`

Use `retrying(policy)` when you need to retry a block of workflow code (multiple activities or
conditional logic) using durable `sleep` backoff and deterministic jitter from the workflow's
seeded `Random`:

```ruby
policy = Mankai::Workflows::RetryPolicy.new(
  max_attempts: 4,
  delay: 10,
  backoff: :exponential,
  jitter: 0.8..1.2
)

retrying(policy) do
  activity!("activities.sync_ledger", account_id: account_id)
end
```
