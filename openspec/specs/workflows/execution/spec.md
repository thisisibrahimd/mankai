# workflows/execution Specification

## Purpose

Defines how a workflow makes progress durably: an append-only history, workflow tasks that replay
it, and atomic commits of each task's decisions.

## Requirements

### Requirement: Event history
Each run SHALL have an append-only history of events, numbered from 1 without gaps. Everything the
run has done or received SHALL be recorded there before it takes effect.

#### Scenario: Reading a run's history
- **WHEN** a run has started, scheduled one activity and received its result
- **THEN** its history is `WorkflowStarted`, `ActivityScheduled`, `ActivityCompleted` with
  positions 1, 2 and 3

### Requirement: Progress through workflow tasks
A run SHALL advance only inside workflow tasks, which are mankai-jobs jobs. A workflow task SHALL
replay the history and run the workflow code until it completes or every path waits.

#### Scenario: Resuming after an activity
- **WHEN** an activity completes
- **THEN** a workflow task is enqueued for the run
- **AND** that task returns the recorded result to the waiting `activity` call and continues the
  code from there

### Requirement: Atomic task commits
A workflow task's new events, the jobs it enqueues, the run's new status and the task job's
completion SHALL commit in one database transaction, or none of them SHALL take effect.

#### Scenario: A crash before commit
- **WHEN** a worker crashes after a workflow task has decided to schedule an activity, but before
  its transaction commits
- **THEN** no event, activity job or status change is visible
- **AND** the task runs again and makes the same decision

### Requirement: One task at a time per workflow
At most one workflow task per workflow id SHALL run at a time. Tasks enqueued meanwhile SHALL wait,
never be dropped, and a task with nothing new to process SHALL finish without changes.

#### Scenario: A signal during a running task
- **WHEN** a signal arrives while a workflow task for that workflow is running
- **THEN** another workflow task is enqueued
- **AND** it runs only after the first commits, and processes the signal

### Requirement: Durability across restarts
A run SHALL survive process crashes, deploys and restarts of every process. Between tasks, its
state SHALL exist only in storage.

#### Scenario: A deploy while a workflow waits
- **WHEN** every process is restarted while a run is waiting on a 1-hour timer
- **THEN** the timer fires on time
- **AND** the run continues with its local variables rebuilt by replay

### Requirement: Thread-safe isolated workflow replay per task
Each workflow task SHALL resolve the workflow component fresh from the container (never caching
component instances across tasks, so reloaded code is used from the next task on) and SHALL execute
each replay in an isolated per-task instance (`workflow.dup` with engine context stored in
Fiber-local storage rather than shared `Workflow` instance variables), because Hanami 3 memoizes
container components across concurrent worker threads.

#### Scenario: Code reloaded in development
- **WHEN** a workflow class is edited and reloaded between two tasks
- **THEN** the next task replays the history with the new class

#### Scenario: Concurrent runs of the same workflow type
- **WHEN** two worker threads replay two different runs of the same memoized workflow component at
  the same time
- **THEN** neither run observes the other's instance state, queries, or execution context

### Requirement: History size limits
The engine SHALL publish a warning notification when a run's history passes 10,000 events, and
SHALL fault the run with error type `history_too_large` past 50,000 events. Both limits SHALL be
configurable.

#### Scenario: A runaway loop
- **WHEN** a workflow loops, scheduling activities until its history exceeds 50,000 events
- **THEN** the run is `faulted` with error type `history_too_large`
