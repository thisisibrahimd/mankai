# Design

## Context

- A finished job has `finished_at` and `outcome` (`succeeded` or `discarded`) on its record. A
  failed job has no `finished_at`: it has a row in the `failed` table (`job_id`, `error`,
  `created_at`), which cascades when the record is deleted. `retry_failed` deletes that row, so a
  job that fails again gets a new one with a new `created_at`.
- `Admin#apply_retention` calls `clear_finished` per queue, then once for `"*"` excluding the named
  queues. `clear_finished` first runs `Store#release_unique_keys` and then skips rows that still have
  a `unique_key` (#14).
- `Store#mark_finished` keeps a succeeded row with an unfinished unique period even when the job
  isn't preserved. `record_failure` releases the unique key of a failed job, and discarded jobs
  release theirs.
- `failed` has an index on `job_id` only. `records` has `[queue, finished_at]` from the controls
  migration.

## Goals / Non-Goals

**Goals:**

- One `retention` option that says, per queue, how long each state lives.
- Exactly today's behaviour for every configuration written for 0.1.
- No migration.

**Non-Goals:**

- Retention for jobs that haven't finished (ready, scheduled, blocked, claimed).
- A `--state` or `--failed` flag on `hanami jobs clear`. The command lives in mankai-jobs core
  and goes through the backend contract, so it needs its own change. `backend.clear_failed` covers
  scripts and recurring tasks meanwhile.
- Retention by job class.

## Decisions

### Shape: a number or a hash per queue

`{"*" => 86_400}` stays as it is, and `{"*" => {succeeded: 86_400, failed: 30 * 86_400}}` is the
new form. Options normalize both to one internal shape, `{queue => {succeeded:, discarded:,
failed:}}`, with `nil` meaning forever, so `apply_retention` has a single code path. A number `n`
normalizes to `{succeeded: n, discarded: n, failed: nil}`. State keys may be Symbols or Strings and
normalize to Symbols.

*Alternative:* a separate `failed_retention` option. Rejected: two maps with their own `"*"` rules
that readers must combine in their head. *Alternative:* top-level states containing queues
(`{failed: {"*" => ...}}`). Rejected: today's top level is queues, and changing it would break 0.1
configurations.

### A missing state is kept forever

`{"*" => {failed: 2_592_000}}` deletes nothing but failed jobs. Deleting data only when the
configuration names it follows "Explicit over implicit" and "Secure defaults": a typo or an omitted
key can't destroy history. Unknown keys raise at boot, so `finished:` or `success:` can't silently
mean "forever" either.

### Failed age comes from `failed.created_at`

That's when the job last failed. A job retried by hand and failed again starts a new clock, which
is what an operator expects. `finished_at` isn't set on failed jobs, and `updated_at` moves for
unrelated reasons.

### Deleting failed jobs without a new index

`clear_failed` walks the `failed` table by primary key in batches,
`failed.created_at < cutoff ORDER BY failed.id LIMIT batch_size`, joined to `records` for the
queue filter, and deletes the matching records (the `failed` rows cascade). Failed rows are
inserted with increasing ids and `created_at`, so the oldest rows sit at the start of the primary
key and each batch stops early. This avoids a migration that existing installs would have to
generate and run.

*Alternative:* add an index on `failed.created_at` to the controls template. Rejected for now: the
template is copied into apps, so existing installs wouldn't get it without a new migration, and the
primary key walk is good enough at the sizes failed tables reach. Revisit if the matrix benchmark
in the tasks shows otherwise.

Measured on PostgreSQL 18.7 (local container), 100,000 failed rows over two queues, batches of 500:

| Pass | Time |
|---|---|
| Nothing due | 0.006 s |
| The oldest 50,000 due | 1.12 s |
| The remaining 25,000 of one queue | 1.16 s |

That's well within one 10-minute retention pass, so no index was added.

### Unique keys

Succeeded and discarded deletion keeps going through `clear_finished`, which already releases ended
periods and skips rows that still hold a key, so the #14 invariant holds unchanged. Failed jobs
have no key to protect, because `record_failure` releases it.

### Events

`apply_retention` publishes `size:` as today plus `succeeded:`, `discarded:` and `failed:`. Adding
keys to a payload doesn't break subscribers. The event is still published only when something was
deleted.

## Risks / Trade-offs

- [An app sets a short `failed` retention and loses failures it wanted to inspect] → Failed
  retention is opt-in per queue, and the README says retried-by-hand jobs restart the clock.
- [Clock skew between processes makes `failed.id` order differ slightly from `created_at` order] →
  The `created_at` filter decides what's deleted; order only affects how early a batch stops.
- [A huge backlog of failed jobs the first time retention is enabled] → Deleted in batches of
  `batch_size`, over as many passes as needed, like finished jobs today.

## Migration Plan

- No schema change. Existing configurations keep their meaning; apps opt in by changing a queue's
  value to a hash.
- Rollback: deploy the previous version after changing hash values back to numbers. Older versions
  reject hash values at boot.
