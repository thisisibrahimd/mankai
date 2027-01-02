# Write activities and retries

Activities perform non-deterministic work—database writes, HTTP requests, mailers, and third-party
API calls—outside the workflow replay loop.

## Keep activities thin

Subclass `Mankai::Workflows::Activity` (or `MyApp::Activity`), inject collaborators with `Deps`,
and delegate domain logic to `Dry::Operation` classes or repositories:

```ruby
module MyApp
  module Activities
    class RecordWelcomeGreeting < MyApp::Activity
      include Deps["operations.record_greeting"]

      def call(name:)
        result = record_greeting.call(name: name)
        return Failure(result.failure) if result.failure?

        greeting = result.value!
        {"id" => greeting.id, "message" => greeting.message}
      end
    end
  end
end
```

Return JSON-safe values (`Hash`, `Array`, `String`, `Integer`, `Float`, `true`, `false`, `nil`), or
`Dry::Monads::Result` (`Success(value)` / `Failure(...)`).

## Configure retries and timeouts

Declare defaults on the activity class or override them per `activity` / `activity!` call:

```ruby
class ChargeCard < MyApp::Activity
  config.queue = "billing"
  retry_policy max_attempts: 5, backoff: :exponential, delay: 2, max_delay: 60, jitter: 0..1
  timeouts start_to_close: 30, schedule_to_close: 300

  def call(order_id:, amount_cents:)
    # ...
  end
end
```

You can also override options at the call site:

```ruby
activity!(
  "activities.charge_card",
  order_id: order_id,
  amount_cents: amount_cents,
  retry_policy: {max_attempts: 3, backoff: :linear, delay: 5},
  timeouts: {start_to_close: 15}
)
```

Use `activity(...)` (without `!`) when you want a `Dry::Monads::Result` (`Success(value)` or
`Failure(Problem)`) instead of raising `Mankai::Workflows::ActivityFailedError`.

To fail permanently without retrying, raise `Mankai::Workflows::NonRetryableError` or return
`Failure(Mankai::Workflows::Problem.new(type: "card_declined", status: 402, detail: "Declined"))`
matched by `non_retryable:` on the retry policy.

## Respect time limits inside long activities

If an activity accepts a `time_limit:` keyword argument, the runner passes the remaining seconds
before the activity's `start_to_close` deadline so you can pass it directly to HTTP client timeouts.

## Transactional activities

Set `config.transactional = true` on the activity class when the activity only writes to the same
SQL database as `mankai-workflows-sql` and you want the activity's writes and its completion event
to commit together.
