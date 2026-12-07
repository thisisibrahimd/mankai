# jobs-sql/transactions Specification

## Purpose

Defines what an enqueue does inside an open transaction on the same database as the jobs tables.

## Requirements

### Requirement: Joining by default
With `in_transaction: :join`, an enqueue inside an open transaction on the same database SHALL
join it. A rollback SHALL remove the job, and workers SHALL NOT see it before the commit.

#### Scenario: A rolled-back signup
- **WHEN** a signup transaction enqueues a welcome job and then rolls back
- **THEN** no welcome job exists

### Requirement: After commit
With `in_transaction: :after_commit`, the backend SHALL write the job after the transaction commits.

#### Scenario: Enqueuing then committing
- **WHEN** a transaction enqueues a job and commits
- **THEN** the job is written after the commit

### Requirement: Raising
With `in_transaction: :raise`, enqueuing inside an open transaction SHALL raise an error.

#### Scenario: Finding dependent code
- **WHEN** code enqueues inside a transaction with `:raise`
- **THEN** an error is raised

### Requirement: Separate databases
When the jobs tables are on a different database from the open transaction, the enqueue SHALL NOT
join it.

#### Scenario: A jobs gateway
- **WHEN** `gateway` is a separate database and a job is enqueued in an app transaction
- **THEN** the job is written at once, regardless of the app transaction's outcome
