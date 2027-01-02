# Compose child workflows and handle updates

Break large orchestrations into independent child workflows and expose validated request/reply
operations on running workflows with updates.

## Start and await child workflows

Use `child` to start a child workflow and await its `Dry::Monads::Result`, or `start_child` to get
a `ChildHandle` and await it later (for example inside `async` / `wait_all`):

```ruby
module MyApp
  module Workflows
    class Checkout < MyApp::Workflow
      def run(order_id:, amount:)
        payment = child("billing.charge", input: {order_id: order_id, amount: amount})
        return {"status" => "payment_failed"} if payment.failure?

        {"status" => "paid", "receipt" => payment.value!}
      end
    end
  end
end
```

Child workflows are registered in `config.workflows` and may reference workflows in another Hanami
slice using a slice-qualified container key (for example `"billing.charge" => "billing:workflows.charge"`).

`child` and `ChildHandle#result` return:

- `Success(result)` when the child completes.
- `Failure[:child_faulted, problem]` when the child faults.
- `Failure[:child_cancelled, reason]` when the child is cancelled or terminated.

### Nesting depth and parent-close policies

- `config.max_child_depth` (default `16`) caps nested child workflow depth. Exceeding it faults
  the parent run with a validation problem.
- `parent_close:` controls what happens to open children when the parent closes:
  - `:terminate` (default): terminates open children immediately.
  - `:request_cancel`: sends graceful cancellation to open children.
  - `:abandon`: leaves open children running independently.

To avoid deadlocks on SQL stores, child completion notifies the parent while holding child lock then
parent lock, while parent-close policies execute in `after_commit` after the parent releases its lock.

## Declare and send synchronous updates

Updates let callers send a validated request to an open workflow and wait for a durable reply.
Declare each update explicitly on the workflow class with a `dry-schema` data schema, an optional
`validate` hook, and a `handle` block:

```ruby
module MyApp
  module Workflows
    class Cart < MyApp::Workflow
      signal :checkout

      update :add_item do
        schema do
          required(:sku).filled(:string)
          required(:qty).filled(:integer)
        end

        validate do |data|
          reject!("quantity must be positive") if data["qty"] <= 0
        end

        handle do |data|
          @items << data
          price = activity!("activities.quote_item", sku: data["sku"], qty: data["qty"])
          {"count" => @items.length, "price" => price}
        end
      end

      def run
        @items = []
        wait_for(:checkout)
        {"items" => @items}
      end
    end
  end
end
```

Incoming update names dispatch strictly against declared updates and resolve the workflow fresh
from the container. If `validate` calls `reject!(reason)` or returns `Failure(reason)`, the caller
receives `Failure[:rejected, reason]` and nothing is written to workflow history.

### Call and fetch updates from the client

```ruby
result = workflows.update(
  "cart-42",
  :add_item,
  data: {sku: "BOOK-1", qty: 2},
  update_id: "upd_req_123",
  wait: 10
)
```

- `wait:` polls monotonically up to `config.max_update_wait` (default `60.0` seconds). If the wait
  expires before the handler finishes, `update` returns `Failure[:pending, update_id]`.
- Call `workflows.fetch_update(update_id)` later to retrieve the stored reply (`Success(reply)` or
  `Failure[:faulted, problem]`).
- Supplying a caller-chosen `update_id` makes the request idempotent per run. Repeating the same
  `update_id` with the same name and data returns the first outcome; repeating it with a different
  name or data returns `Failure[:update_id_conflict, update_id]`.
- Expected failures return `Failure(:unknown_update)`, `Failure[:invalid_input, errors]`,
  `Failure(:not_found)`, `Failure(:closed)`, `Failure[:rejected, reason]`,
  `Failure[:pending, update_id]`, `Failure[:update_id_conflict, update_id]`, or
  `Failure[:faulted, problem]`.
