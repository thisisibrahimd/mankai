# Run long-running and local activities

Use heartbeats, async completion, and local activities to handle both very long operations and
brief low-latency steps without sacrificing durability.

## Heartbeat long-running activities

Call `heartbeat(details)` inside an activity to report liveness and checkpoint JSON-safe progress.
Heartbeats are throttled with `Process::CLOCK_MONOTONIC` without holding a mutex across database
I/O. If an attempt fails or times out, the next retry can read the last recorded checkpoint with
`heartbeat_details`:

```ruby
module MyApp
  module Activities
    class ImportCsv < MyApp::Activity
      def call(file_id:)
        start_row = (heartbeat_details || {})["row"] || 0

        each_row(file_id, from: start_row) do |row_index, row|
          import_row(row)
          heartbeat({"row" => row_index})
        end

        {"imported" => true}
      end
    end
  end
end
```

Pass `heartbeat_timeout:` when scheduling the activity:

```ruby
activity!(
  "activities.import_csv",
  file_id: file_id,
  heartbeat_timeout: 30,
  retry_policy: {max_attempts: 3, delay: 5}
)
```

- If no heartbeat arrives within `heartbeat_timeout` seconds, the watchdog times out the attempt
  with problem type `"timeout"` and retries according to the activity's retry policy.
- If the owning workflow or cancellation scope is cancelled while the activity is running, the
  next flushed `heartbeat` raises `Mankai::Workflows::CancelledError` inside the activity so it
  can clean up and stop.

## Complete activities asynchronously from webhooks

When an activity triggers external work that finishes later (such as a payment provider or human
review), call `async_completion!` to issue a one-time completion token and finish the activity
without completing the workflow step:

```ruby
module MyApp
  module Activities
    class RequestApproval < MyApp::Activity
      include Deps["clients.approvals"]

      def call(request_id:)
        token = async_completion!
        approvals.create(request_id: request_id, callback_token: token)
        nil
      end
    end
  end
end
```

When the external callback arrives, resolve or fail the activity with the client:

```ruby
workflows.complete_activity(token, {"approved_by" => "ada"})
# Or on failure:
workflows.fail_activity(token, Mankai::Workflows::Problem.runtime(detail: "Approval rejected"))
```

Completion tokens carry 256 random bits, are stored only as SHA-256 digests under a unique index,
are compared timing-safely, and are invalidated automatically on completion, failure, timeout, or
run close. Reused, timed-out, malformed, or non-`String` tokens return `Failure(:invalid_token)`.

## Run brief steps inline with `local_activity`

Use `local_activity` or `local_activity!` for fast, low-latency operations (such as reading a local
cache or config lookup) that do not justify a full queued activity round-trip:

```ruby
rate = local_activity!("activities.lookup_tax_rate", country: country, timeout: 5)
```

Local activities resolve fresh from the container, run outside workflow replay guards with a
cooperative monotonic `Mankai::Jobs::TimeLimit` (default `10` seconds), and record a
`LocalActivityRecorded` event so replay never executes them a second time. If a local activity's
retry backoff exceeds its `timeout` budget, the engine commits a durable timer and resumes the
next retry in a later workflow task.

!!! warning "Keep local activities brief"
    Local activities execute inside the workflow task while the run holds its `workflow_open_runs`
    row lock. Keep `timeout` short (at most 10 seconds) and use regular `activity` / `activity!`
    for slow network calls, heavy queries, or long-running work.
