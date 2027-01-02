# workflows/cancellation-scopes Specification

## Purpose

Lets workflow code cancel, time-limit and retry a block of work as a unit, covering every activity,
timer, wait and future started inside the block.

## Requirements

### Requirement: Cancellation scopes
`cancellation_scope { |scope| … }` SHALL let code cancel everything started inside the block, and
nothing outside it. Cancelling a scope SHALL raise a cancellation at the block's current wait.

#### Scenario: Cancelling one scope
- **WHEN** a workflow runs two scopes concurrently and cancels the first
- **THEN** only the first scope's pending activities and timers are cancelled

### Requirement: Block timeouts
`with_timeout(seconds) { … }` SHALL interrupt the block when the time passes, cancel its pending
work, and raise an error of type `timeout` (status 408) where the block was entered.

#### Scenario: A slow block
- **WHEN** `with_timeout(60)` wraps two activities that together take 90 seconds
- **THEN** after 60 seconds the block is interrupted, and its pending activity is cancelled
- **AND** the workflow can rescue the `timeout` error and continue

### Requirement: Block retries
`retrying(policy) { … }` SHALL re-run the whole block after errors that match the policy, using
durable sleeps between attempts with deterministic jitter, until it succeeds or the policy's limits
are reached.

#### Scenario: Retrying a multi-step block
- **WHEN** a block of two activities fails on the second activity once, under a policy allowing 3
  attempts with a 10-second delay
- **THEN** the block sleeps 10 seconds, runs both activities again, and returns the second
  attempt's result
