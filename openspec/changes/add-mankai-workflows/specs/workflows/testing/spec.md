# Spec Delta

## Purpose

Lets apps test workflows quickly and without a database: an in-memory environment with time
skipping and activity stubs, plus replay testing against real histories.

## ADDED Requirements

### Requirement: In-memory test environment
The test kit SHALL run workflows, activities and timers in memory and inline, with no database or
worker process.

#### Scenario: Testing a workflow end to end
- **WHEN** a spec starts a workflow in the test environment
- **THEN** it runs to its first wait before `start` returns

### Requirement: Time skipping
The test environment SHALL advance a virtual clock on request, firing every timer due by the new
time, in order.

#### Scenario: Skipping a week
- **WHEN** a spec starts a workflow that sleeps 7 days, then advances the clock 7 days
- **THEN** the workflow continues past the sleep with no real waiting

### Requirement: Activity stubs
The test environment SHALL let a spec replace an activity by key with a block or a fixed Result.

#### Scenario: A failing payment
- **WHEN** a spec stubs `activities.charge` to return `Failure[:card_expired, {}]`
- **THEN** the workflow under test receives that Failure

### Requirement: Replay testing
The test kit SHALL replay an exported history against current workflow code. It SHALL return
`Success`, or `Failure` describing the first mismatch, and SHALL offer an RSpec matcher.

#### Scenario: Catching a breaking change before deploy
- **WHEN** a spec replays a production history against code that swapped two activities
- **THEN** the replay returns `Failure` naming the expected and actual commands at that position
- **AND** `expect(history).to be_replayable_by(Workflow)` fails

### Requirement: Shared store examples
The core gem SHALL ship shared RSpec examples for the store contract. Every store, including the
memory and SQL stores, SHALL pass them.

#### Scenario: Running the contract against the SQL store
- **WHEN** the mankai-workflows-sql suite runs
- **THEN** it includes the shared store examples, and they pass on every database in the matrix
