# Spec Delta

## Purpose

Runs short activities directly inside the workflow task, recording their results, to avoid two
queue hops for fast steps.

## ADDED Requirements

### Requirement: Local activities
`local_activity(key, **input)` SHALL run the activity in the current workflow task's process,
outside the workflow Fiber's guards, and record its Result before the workflow continues.

#### Scenario: A fast lookup
- **WHEN** a workflow runs a local activity that reads a price from the database
- **THEN** no activity job is enqueued
- **AND** the result is recorded and returned on replay without running the activity again

### Requirement: Local activity limits
A local activity SHALL have a start-to-close timeout of at most 10 seconds by default. Retries
longer than the task's budget SHALL continue as durable timers.

#### Scenario: A local activity that keeps failing
- **WHEN** a local activity's retry delay grows beyond 10 seconds
- **THEN** the task commits, a timer is scheduled, and the next attempt runs in a later task
