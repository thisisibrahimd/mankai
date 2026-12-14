# Proposal

## Why

Retention treats every finished job the same and never touches failed jobs. Apps can't keep
discarded jobs longer than succeeded ones for debugging, and failed jobs pile up forever unless an
operator deletes them one by one with `discard_failed`. Busy apps either accept an unbounded failed
table or write their own cleanup against private tables.

## What Changes

- A queue's `retention` value can be a hash of seconds per state: `succeeded`, `discarded` and
  `failed`. A state left out of the hash is kept forever.
- A number keeps today's meaning: it applies to succeeded and discarded jobs, and failed jobs are
  kept forever. Existing configurations behave exactly as before.
- Retention can delete failed jobs, but only when a `failed` entry asks for it. A failed job's age
  is measured from when it failed.
- Retention keeps a succeeded job with an unfinished unique period until the period ends, whatever
  its state's retention says.
- New `backend.clear_failed(older_than:, queue:)` deletes failed jobs on demand, mirroring
  `clear_finished`.
- `mankai.jobs.sql.apply_retention` adds `succeeded:`, `discarded:` and `failed:` counts next to
  `size:`.
- An unknown state key, or a value that isn't positive seconds or `nil`, raises a configuration error
  when the backend is built.

No breaking changes, no migration.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `jobs-sql/retention`: retention per state, failed-job retention, `clear_failed`, unique keys.
- `jobs-sql/events`: per-state counts on `apply_retention`.

## Impact

- `mankai-jobs-sql`: `Options#normalize_retention`, `Admin#apply_retention`, a new
  `Admin#clear_failed` and `Backend#clear_failed`, the `apply_retention` event payload.
- Docs: the mankai-jobs-sql README ("Retention per queue" and options table) and
  `docs/guides/jobs/sql-backend.md`.
- No change to mankai-jobs core, the CLI, or the schema. `hanami jobs clear` is unchanged.
