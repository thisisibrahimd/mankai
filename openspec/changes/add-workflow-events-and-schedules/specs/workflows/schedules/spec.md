# Spec Delta

## Purpose

Starts workflow runs on schedules declared in configuration: cron expressions, fixed intervals,
delays after completion, and events, with overlap policies, pause and resume.

## ADDED Requirements

### Requirement: Declared schedules
Schedules SHALL be declared in the provider's `schedules` setting, each with a name, a workflow
type, input and one trigger: `cron`, `every`, `after` or `on`. A `cron` or `every` schedule MAY set
`overlap` to `:skip` (the default) or `:allow`; an unknown value SHALL raise a configuration error
at boot. Each schedule SHALL get a lowercase ULID prefixed `sch`.

#### Scenario: A nightly report
- **WHEN** the provider declares `"nightly-report" => {workflow: "reports.nightly", cron: "0 2 * *
  *"}`
- **THEN** a `reports.nightly` run starts at 02:00 every day

#### Scenario: An unknown overlap policy
- **WHEN** the provider declares a schedule with `overlap: :buffer`
- **THEN** boot raises a configuration error naming the invalid `overlap` value

### Requirement: Interval schedules
A `cron` or `every` schedule SHALL start a run at each due time. Its `overlap` setting SHALL decide
what happens when an earlier run is still open: `:skip` (the default) starts no run and advances
`next_at`, and `:allow` starts another run. A skipped tick SHALL NOT produce a catch-up run later.
`overlap` SHALL NOT apply to `after` or `on` schedules.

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

### Requirement: Synchronised from configuration
At boot, stored schedules SHALL be synchronised with the configuration: new ones created, changed
ones updated, and removed ones deleted. A schedule's pause state SHALL be kept across boots.

#### Scenario: Removing a schedule
- **WHEN** a deploy removes `nightly-report` from the configuration
- **THEN** no further runs start for it after boot

### Requirement: Pausing schedules
The client and CLI SHALL pause and resume schedules by name. A paused schedule SHALL start no runs,
and SHALL NOT start the runs it missed when resumed.

#### Scenario: A paused cron schedule
- **WHEN** `nightly-report` is paused for three days and then resumed
- **THEN** no runs started during the pause, and the next run starts at the next 02:00

### Requirement: Skipped schedule notifications
The engine SHALL publish `mankai.workflows.schedule.skipped` when a due `cron` or `every` tick
starts no run because of `overlap: :skip`, after the transaction that advanced `next_at` commits.
The payload SHALL carry the schedule name and the skipped `next_at`, and no secrets.

#### Scenario: Observing a skipped tick
- **WHEN** an `every` schedule's tick is skipped while a run is open
- **THEN** one `mankai.workflows.schedule.skipped` notification is published for that tick
