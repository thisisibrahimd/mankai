# workflows/continue-as-new Specification

## Purpose

Keeps long-lived workflows' histories bounded, by closing a run and continuing the same workflow id
as a fresh run with new input.

## Requirements

### Requirement: Continuing as a new run
`continue_as_new(**input)` SHALL close the current run as `completed`, with close reason
`continued_as_new`. In the same transaction, it SHALL start a new run with the same workflow id, a
new run id, the given input, and an empty history.

#### Scenario: A subscription loop
- **WHEN** a monthly billing workflow calls `continue_as_new(month: next_month)` at the end of each
  cycle
- **THEN** the workflow id stays the same, and each run's history covers one month

### Requirement: Signals carry over
Signals received but not yet consumed by the closing run SHALL be delivered to the new run, in
order.

#### Scenario: A signal arriving during the switch
- **WHEN** a signal is recorded on the old run after its last `wait_for`, but before it continued
  as new
- **THEN** the new run's first `wait_for` of that name returns it

### Requirement: Suggested continuation
`info` SHALL report whether continuing as new is suggested, once the history passes a configurable
threshold (default 5,000 events).

#### Scenario: A history passing the threshold
- **WHEN** a run's history reaches 5,000 events
- **THEN** `info.continue_as_new_suggested` is true
