# Spec Delta

## Purpose

Runs the DSL's control-flow tasks and flow directives with the semantics the spec defines, on top of
the core engine's durable primitives.

## ADDED Requirements

### Requirement: Sequential tasks and flow directives
`do` SHALL run subtasks in order. `then` SHALL support `continue`, `exit`, `end` and a task name
in the same scope. A task name outside the current scope SHALL be rejected at boot.

#### Scenario: Jumping to a task
- **WHEN** a task's `then` names a later task in the same `do`
- **THEN** the tasks between them are skipped

#### Scenario: Ending the workflow
- **WHEN** a nested task's `then` is `end`
- **THEN** the run completes with that task's transformed output

### Requirement: Conditional tasks
A task's `if` SHALL skip it when the expression is false, making its raw input its output.

#### Scenario: Skipping a task
- **WHEN** a task has `if: ${ .amount > 500 }`, and the input amount is 100
- **THEN** the task is skipped, and the next task receives the same input

### Requirement: set, switch and for
`set` SHALL produce its object or expression result. `switch` SHALL take the first matching case,
or the default. `for` SHALL iterate with its `each` and `at` variables while `while` holds.

#### Scenario: A switch default
- **WHEN** no `when` in a `switch` matches, and a default case exists
- **THEN** the default case's `then` directive is followed

### Requirement: raise
`raise` SHALL fault the task with the inline or referenced error, with `type` and `status` set.

#### Scenario: Raising a referenced error
- **WHEN** a task raises the error `notAvailable` defined in `use.errors`
- **THEN** the task faults with that error's type, status, title and detail

### Requirement: try, catch and retry
`try` SHALL run its tasks. `catch` SHALL handle errors that match `errors.with`, `when` and not
`exceptWhen`, binding them as `as`, then run `catch.do` and follow `catch.then`. `retry` SHALL
re-run the `try` block under its policy.

#### Scenario: Retrying a communication error
- **WHEN** a `try` contains an HTTP call that fails twice with `communication` errors, under a
  retry policy of 3 attempts with exponential backoff
- **THEN** the call runs three times with durable waits between attempts, and the third succeeds

### Requirement: wait
`wait` SHALL pause the workflow durably for its ISO 8601 or object duration.

#### Scenario: A one-day wait
- **WHEN** a task waits `P1D`
- **THEN** the run is `waiting`, and resumes one day later after any restarts

### Requirement: fork
`fork` SHALL run its branches concurrently. Without `compete`, the output SHALL be the branch
outputs in declaration order. With `compete`, it SHALL be the first finished branch's output, and
the other branches SHALL be cancelled.

#### Scenario: A competing fork
- **WHEN** a fork with `compete: true` has two branches, and the second finishes first
- **THEN** the fork's output is the second branch's output, and the first branch's pending work
  is cancelled

### Requirement: Timeouts
Workflow and task `timeout`s SHALL interrupt the workflow or task abruptly when exceeded, raising
an error of type `timeout` (status 408). If uncaught, it SHALL fault the run.

#### Scenario: A task timeout inside try
- **WHEN** a task with a 30-second timeout runs longer, inside a `try` that catches `timeout`
- **THEN** the task is interrupted, and the catch block runs
