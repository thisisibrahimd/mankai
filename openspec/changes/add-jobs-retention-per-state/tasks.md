# Tasks

## 1. Options

- [ ] 1.1 Extend `Options#normalize_retention` to accept seconds, `nil` or a hash with `succeeded`, `discarded` and `failed` (Symbol or String keys), normalizing every queue to `{succeeded:, discarded:, failed:}`; verify option specs for a number, `nil`, a partial hash, string keys, an unknown state (error lists the three states) and a non-positive value
- [ ] 1.2 Keep the dispatcher's retention timer starting only when retention would delete something, and verify a processes spec where `{"*" => {}}` starts no timer

## 2. Deleting failed jobs

- [ ] 2.1 Add `Admin#clear_failed(older_than:, queue: nil, excluding_queues: [], batch_size: 500)` that walks `failed` by id, filters by `created_at` and queue, and deletes the records; verify specs for age, queue, excluded queues, batching, and that succeeded and discarded jobs are untouched
- [ ] 2.2 Add public `Backend#clear_failed(older_than:, queue: nil)` with YARD (`@api public`, `@since` the next version), and verify a backend spec
- [ ] 2.3 Verify a spec where a job failed long ago, was retried by hand and failed again recently, and isn't deleted

## 3. Applying retention per state

- [ ] 3.1 Rework `Admin#apply_retention` on the normalized shape: succeeded and discarded through `clear_finished` filtered by `outcome`, failed through `clear_failed`, each with the `"*"` exclusion rule; verify specs for every scenario in `specs/jobs-sql/retention`
- [ ] 3.2 Verify that 0.1-style configurations give the same deletions as before (table-driven spec over the existing retention specs, unchanged)
- [ ] 3.3 Verify the unique-period scenario: a one-day period, one-hour succeeded retention, the row survives and a duplicate is rejected
- [ ] 3.4 Publish `apply_retention` with `size:`, `succeeded:`, `discarded:` and `failed:`, and verify the event spec

## 4. Documentation and release notes

- [ ] 4.1 Update the mankai-jobs-sql README: options table row, "Retention per queue" (per-state hash, forever by default, failed age, unique periods, `clear_failed`), and verify with `make docs/build`
- [ ] 4.2 Update the retention section of `docs/guides/jobs/sql-backend.md`, replacing "Retention never deletes failed jobs", and verify with `make docs/build`
- [ ] 4.3 Add a changie fragment (Added) for mankai-jobs-sql with `make changie/new GEM_NAME=mankai-jobs-sql`, and verify `scripts/changelog-check origin/main`

## 5. Integration

- [ ] 5.1 Run `make lint/all` and `make test/all`, and verify both pass
- [ ] 5.2 Run `make db/up && make test/matrix`, and verify the retention specs pass on PostgreSQL, MySQL and MariaDB; time `clear_failed` over 100,000 failed rows on PostgreSQL and record the result in design.md

## Workflow follow-up

- `add-jobs-wakeup-notifications` also modifies "Backend events". Whichever change archives second must rebase its delta onto the archived list.
- Archive the change from its worktree after review, then merge it with `wt merge`.
