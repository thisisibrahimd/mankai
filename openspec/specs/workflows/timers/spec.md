# workflows/timers Specification

## Purpose

Durable timers: workflow code that sleeps or waits with a timeout holds no thread or process, and
resumes on time after restarts.

## Requirements

### Requirement: Durable sleep
`sleep(seconds)` in workflow code SHALL record a timer, end the current task, and resume the
workflow once the timer has fired, on any worker.

#### Scenario: Sleeping three days
- **WHEN** a workflow calls `sleep(3 * 86_400)`
- **THEN** no worker thread is held while it waits
- **AND** the workflow continues after three days, even if every process restarted meanwhile

### Requirement: Timers fire no earlier than due
A timer SHALL never fire before its due time. It SHALL fire after its due time within the
dispatcher's polling interval when workers are available.

#### Scenario: A timer due at 10:00
- **WHEN** a timer is due at 10:00:00 and the dispatcher polls every second
- **THEN** `TimerFired` is recorded at or after 10:00:00, normally by 10:00:01

### Requirement: Cancelled timers don't fire
A timer cancelled before it fires SHALL never record `TimerFired` or wake the workflow.

#### Scenario: A wait satisfied before its timeout
- **WHEN** a workflow waits for a signal with a 1-day timeout, and the signal arrives after an
  hour
- **THEN** the timeout timer is cancelled
- **AND** no `TimerFired` event is recorded for it
