# Use signals and queries

Signals send external events into a running workflow. Queries inspect a workflow's current state
read-only without mutating history.

## Declare and wait for signals

Declare each accepted signal name on the workflow class (optionally with a `dry-schema` block),
then block on it with `wait_for` or `wait_for_any`:

```ruby
class ApprovalWorkflow < MyApp::Workflow
  signal :approved do
    required(:approver_id).filled(:string)
  end
  signal :rejected

  def run(request_id:)
    event = wait_for_any(:approved, :rejected, timeout: 86_400)
    return {"status" => "expired"} if event.nil?

    {"status" => event.name.to_s, "payload" => event.data}
  end
end
```

Deliver a signal from an action or job:

```ruby
workflows.signal("req-42", :approved, {approver_id: "usr-9"})
```

If a signal arrives before the workflow reaches `wait_for`, the engine buffers it in history and
delivers it immediately when the workflow calls `wait_for`.

## Atomically signal or start a workflow

Use `signal_with_start` when a signal may arrive before the workflow exists:

```ruby
workflows.signal_with_start(
  "cart_abandonment",
  id: "cart-#{cart.id}",
  input: {cart_id: cart.id},
  signal: :item_added,
  signal_data: {sku: item.sku}
)
```

If the run does not exist yet, the engine starts it and records the signal atomically. If an open
run already exists for that ID, the engine delivers the signal to it.

## Expose read-only queries

Declare `query` blocks on the workflow class to read instance state computed during replay:

```ruby
class ApprovalWorkflow < MyApp::Workflow
  query :summary do
    {"stage" => @stage, "approver" => @approver}
  end
end
```

Call `workflows.query(workflow_id, :summary)` from anywhere in your app. Queries replay the
recorded history read-only without writing events or enqueueing jobs.
