# jobs/events Specification

## Purpose

Publishes job lifecycle events on the app's notifications bus, so apps can observe enqueues, runs,
retries and failures.

## Requirements

### Requirement: Core events
When the container has a notifications bus, mankai-jobs SHALL publish:
- `mankai.jobs.enqueue` (`envelope:`), `mankai.jobs.enqueue_many` (`envelopes:`)
- `mankai.jobs.perform` (`envelope:`, `job:`, plus `exception:` if one was raised)
- `mankai.jobs.retry`, `.snooze`, `.discard`, `.fail` (`envelope:`, `outcome:`)
- `mankai.jobs.hung` (`envelope:`, `running_for:`, `time_limit:`, `backtrace:`)

#### Scenario: Observing a failure
- **WHEN** a job fails permanently
- **THEN** `mankai.jobs.fail` is published with its envelope and outcome

#### Scenario: Observing a hung run
- **WHEN** a run is detected as hung
- **THEN** `mankai.jobs.hung` is published once, with its envelope, how long it has run, its deadline (or `nil`) and its thread's backtrace

### Requirement: Registration when the provider starts
The events SHALL be registered when the provider starts, so subscribers can subscribe in the
provider's `after(:start)` block. Subscribing earlier SHALL raise dry-monitor's error.

#### Scenario: Subscribing in after(:start)
- **WHEN** an app subscribes to `mankai.jobs.fail` inside the provider's `after(:start)` block
- **THEN** the subscription succeeds

### Requirement: Backend events
Backends SHALL register their own events through the context's instrumenter, under
`mankai.jobs.<name>`, before they publish them.

#### Scenario: A backend event
- **WHEN** a backend registers `:"redis.claim"` and instruments it
- **THEN** subscribers receive `mankai.jobs.redis.claim`
