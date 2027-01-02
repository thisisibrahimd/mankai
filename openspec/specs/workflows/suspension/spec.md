# workflows/suspension Specification

## Purpose

Lets operators and code pause a workflow run, so it makes no progress, and later resume it, as the
CNCF lifecycle's suspended status requires.

## Requirements

### Requirement: Suspending a run
`suspend(workflow_id)` SHALL set the open run's status to `suspended`. While suspended, workflow
tasks SHALL exit without running code, and incoming signals, results and timers SHALL be recorded
but not processed.

#### Scenario: A timer firing while suspended
- **WHEN** a suspended run's timer fires
- **THEN** `TimerFired` is recorded
- **AND** the workflow code doesn't advance until the run is resumed

### Requirement: Running activities continue while suspended
Activities already running when a run is suspended SHALL finish, and their results SHALL be
recorded. Activities not yet started SHALL wait until the run is resumed.

#### Scenario: A queued activity
- **WHEN** a run is suspended while one activity is queued and another is running
- **THEN** the running one completes, and its result is recorded
- **AND** the queued one starts only after resume

### Requirement: Resuming a run
`resume(workflow_id)` SHALL restore the status the run would have without suspension, and enqueue a
workflow task that processes everything recorded meanwhile.

#### Scenario: Resuming after a signal
- **WHEN** a run receives a signal while suspended, and is then resumed
- **THEN** the workflow processes the signal in its next task

### Requirement: Suspension events
Suspending and resuming SHALL publish pre-registered `mankai.workflows.workflow.suspended` and
`mankai.workflows.workflow.resumed` notifications (registered up front in `ProviderSource#prepare`),
and SHALL return `Failure(:closed)` for closed runs.

#### Scenario: Suspending a completed run
- **WHEN** an operator suspends a workflow whose run has completed
- **THEN** the client returns `Failure(:closed)`
