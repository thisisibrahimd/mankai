# Define and start workflows

This guide shows how to define workflow classes, validate inputs, start runs with idempotency
policies, and handle cancellation and timeouts.

## Define a workflow class

Subclass `Mankai::Workflows::Workflow` (or your app's `MyApp::Workflow` base class) and implement
`#run`. Declare an `input_schema` block (powered by `dry-schema`) to validate incoming keyword
arguments before a run starts:

```ruby
module MyApp
  module Workflows
    class FulfillOrder < MyApp::Workflow
      config.queue = "orders"
      config.execution_timeout = 86_400 # 24 hours

      input_schema do
        required(:order_id).filled(:string)
        required(:amount_cents).filled(:integer, gt?: 0)
      end

      def run(order_id:, amount_cents:)
        receipt = activity!("activities.charge_card", order_id: order_id, amount_cents: amount_cents)
        activity!("activities.ship_order", order_id: order_id)
        {"order_id" => order_id, "receipt_id" => receipt["id"]}
      end
    end
  end
end
```

Register every workflow type explicitly in `config/providers/workflows.rb`:

```ruby
config.workflows = {
  "fulfill_order" => "workflows.fulfill_order"
}
```

## Start workflows with idempotency policies

Call `workflows.start` from an action, operation, or job. Supply a deterministic `id:` (such as
`"order-#{order.id}"`) so duplicate requests do not start duplicate runs:

```ruby
result = workflows.start(
  "fulfill_order",
  id: "order-#{order.id}",
  order_id: order.id,
  amount_cents: order.total_cents,
  id_conflict: :return_existing, # :fail (default) or :return_existing
  id_reuse: :allow_if_failed     # :allow (default), :allow_if_failed, or :reject_duplicate
)
```

If `workflows.start` runs inside an open database transaction on `jobs_backend.transaction_database`,
the workflow run and its initial task commit or roll back with your transaction.

## Use durable timers

Call `sleep(seconds)` inside `#run` to pause a workflow without holding a worker thread:

```ruby
sleep(3600) # resumes in 1 hour, even across worker restarts
```

## Handle graceful cancellation

When a caller runs `workflows.cancel(workflow_id, reason: ...)`, the engine raises
`Mankai::Workflows::CancelledError` at the workflow's current wait point. Wrap compensating
activities in `shielded` so cleanup completes before the run closes as `cancelled`:

```ruby
def run(order_id:, amount_cents:)
  charge = activity!("activities.charge_card", order_id: order_id, amount_cents: amount_cents)
  wait_for(:warehouse_packed, timeout: 7200)
  {"status" => "shipped"}
rescue Mankai::Workflows::CancelledError
  shielded do
    activity!("activities.refund_card", charge_id: charge["id"])
  end
  raise
end
```
