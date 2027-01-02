# Spec Delta

## Purpose

Starts workflow runs on schedules declared in configuration: cron expressions, fixed intervals,
delays after completion, and events, with overlap policies, pause and resume.

## ADDED Requirements

### Requirement: Declared schedules
Schedules SHALL be declared in the provider's `schedules` setting, each with a name (slice-qualified
for slice providers, e.g. `"billing:nightly-report"`), a registered `workflow` type, input, and one
trigger (`cron`, `every`, `after`, or `on`). `cron`/`every` schedules MAY set `overlap` to `:skip`
(default) or `:allow`. Each schedule SHALL get a lowercase ULID prefixed `sch`.

#### Scenario: A nightly report
- **WHEN** the provider declares `"nightly-report" => {workflow: "reports.nightly", cron: "0 2 * *
  *"}`
- **THEN** a `reports.nightly` run starts at 02:00 every day

### Requirement: Schedule validation at boot
At `ProviderSource#start`, the provider SHALL validate every schedule in pure Ruby with zero DB
queries—rejecting invalid cron syntax, non-positive/non-finite `every:`/`after:`, unknown `overlap`,
unknown `workflow` type, conflicting triggers, invalid-encoding names, or invalid input schemas
with `Mankai::Workflows::ConfigurationError`.

#### Scenario: An unknown overlap policy or invalid schedule at boot
- **WHEN** the provider declares a schedule with `overlap: :buffer`, invalid cron, `every: Float::INFINITY`, or an
  unregistered workflow type
- **THEN** boot raises `Mankai::Workflows::ConfigurationError` without querying the database

### Requirement: Interval schedules
A `cron` or `every` schedule SHALL start a run at each due time (computing and storing `next_at` in
UTC `.getutc`). Its `overlap` setting SHALL decide what happens when an earlier run is still open:
`:skip` (the default) starts no run and advances `next_at`, and `:allow` starts another run. A
skipped tick SHALL NOT produce a catch-up run later. `overlap` SHALL NOT apply to `after` or `on`
schedules.

#### Scenario: Overlapping runs allowed
- **WHEN** a schedule declares `every: 300, overlap: :allow`, and a run takes 7 minutes
- **THEN** the next run still starts on time

#### Scenario: Skipping an overlapping start
- **WHEN** a schedule runs every 5 minutes with the default `overlap`, and a run takes 7 minutes
- **THEN** the 5-minute tick starts no second run, and no catch-up run starts later

#### Scenario: A slow cron run
- **WHEN** a daily cron schedule's 02:00 run is still open at the next 02:00, with the default
  `overlap`
- **THEN** no second run starts, and no catch-up run starts later

### Requirement: After-completion schedules
An `after` schedule SHALL start its next run the given duration after the previous run closes.

#### Scenario: Polling with a pause
- **WHEN** a schedule has `after: 600`, and a run completes at 10:00
- **THEN** the next run starts at 10:10

### Requirement: Event schedules
An `on` schedule SHALL behave as a start subscription, starting a run with the consumed events as
input.

#### Scenario: Starting on events
- **WHEN** a schedule declares `on: {one: {type: "com.shop.order.placed"}}`, and that event is
  emitted
- **THEN** a run starts with the event in its input

### Requirement: Zero DB writes at boot & worker upsert
`ProviderSource#start` SHALL perform zero DB queries or writes. On the first
`mankai.workflows.schedule_tick` per worker process (fork-safe via PID tracking), the worker SHALL
non-destructively upsert loaded slice(s)' declared schedules (preserving `paused` and `last_run_id`)
without deleting rows from other slices or newer deploys, skipping stale rows with a warning.

#### Scenario: Worker boots under partial slice loading
- **WHEN** a worker boots with `HANAMI_SLICES=billing` and runs its first `schedule_tick`
- **THEN** only `billing:` schedules are upserted and other slices' schedules remain untouched

### Requirement: Explicit schedule sync and pruning
`hanami workflows schedules sync [--prune]` and `client.sync_schedules(prune: false)` SHALL
reconcile stored schedules explicitly, pruning only rows owned by the loaded slice(s) when
`--prune` / `prune: true` is passed.

#### Scenario: Removing a schedule safely under partial slice loading
- **WHEN** a deploy removes `nightly-report` from the app configuration, or a worker boots with
  `HANAMI_SLICES=billing`
- **THEN** no further runs start for `nightly-report`, other slices' schedules are untouched, and
  running `hanami workflows schedules sync --prune` removes only the obsolete schedule row

### Requirement: Pausing schedules
The client and CLI SHALL pause and resume schedules by name, returning `Success(Schedule)` (an
immutable `Data.define` record) or `Failure(:not_found)` when the schedule does not exist. A paused
schedule SHALL start no runs, and SHALL NOT start the runs it missed when resumed.

#### Scenario: A paused cron schedule
- **WHEN** `nightly-report` is paused for three days and then resumed
- **THEN** `pause_schedule` and `resume_schedule` return `Success(Schedule)`, no runs started during
  the pause, and the next run starts at the next 02:00

### Requirement: Schedule notifications
The engine SHALL publish pre-registered `mankai.workflows.schedule.triggered` when a schedule
starts a run and `mankai.workflows.schedule.skipped` when a due `cron` or `every` tick starts no
run because of `overlap: :skip`, both after commit and registered up front in
`ProviderSource#prepare`. Payloads SHALL carry the schedule name, `run_id` (when triggered) or
skipped `next_at`, and no secrets.

#### Scenario: Observing a triggered and skipped tick
- **WHEN** an `every` schedule starts a run and its next tick is skipped while that run is open
- **THEN** `mankai.workflows.schedule.triggered` and then `mankai.workflows.schedule.skipped` are
  published after their respective commits
