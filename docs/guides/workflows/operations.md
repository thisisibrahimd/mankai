# Operate and monitor workflows

Workflows run on the same `hanami jobs start` worker processes as regular jobs. This guide covers
CLI operations, retention cleanup, history limits, and monitoring events.

## Inspect and control runs from the CLI

```bash
# List open or faulted runs
bundle exec hanami workflows list --status=faulted --limit=25

# Inspect the latest run for a workflow ID
bundle exec hanami workflows show order-42

# View event history or export JSON for replay debugging
bundle exec hanami workflows history order-42
bundle exec hanami workflows export order-42 > order-42.json

# Gracefully cancel or immediately terminate an open run
bundle exec hanami workflows cancel order-42 --reason="customer cancelled"
bundle exec hanami workflows terminate order-42 --reason="stuck external system"

# Retry a closed run (optionally replacing input with a strict JSON object)
bundle exec hanami workflows retry order-42
bundle exec hanami workflows retry order-42 --input='{"order_id":"42","amount_cents":500}'
```

## Configure workers and queues

Workflow tasks, timers, watchdogs, and cleanup jobs default to the `mankai-workflows` queue with
priority `-10`, while activities default to `default`. Ensure your `mankai-jobs-sql` workers serve
both queues:

```ruby
Mankai::Jobs::SQL.backend(
  workers: [{queues: ["mankai-workflows", "default"], threads: 4}],
  dispatchers: [{polling_interval: 1}]
)
```

## Schedule closed-run retention cleanup

`mankai.workflows.cleanup` deletes closed runs older than `config.retention` (default: 30 days).
Schedule it in `config/recurring.yml` alongside your other recurring jobs:

```yaml
production:
  workflows_cleanup:
    job: mankai.workflows.cleanup
    schedule: "0 3 * * *"
    queue: mankai-workflows
```

## Monitor notifications and history growth

Subscribe to `mankai.workflows.*` events on `notifications` (for example `mankai.workflows.non_determinism`,
`mankai.workflows.history.large`, `mankai.workflows.workflow.faulted`, and
`mankai.workflows.activity.timed_out`) to alert on replay mismatches, growing histories, or
failing activities. See the [`mankai-workflows` reference](../../reference/workflows/index.md#notifications)
for the complete list of 16 events.
