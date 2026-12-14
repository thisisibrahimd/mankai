# Spec Delta

## MODIFIED Requirements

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
