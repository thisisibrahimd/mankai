# workflows/child-workflows Specification

## Purpose

Lets a workflow start other registered workflows as children, wait for their results or leave them
running, and control what happens to them when the parent closes.

## Requirements

### Requirement: Starting children
`start_child(type, input:, id: nil)` SHALL start a run of a registered workflow as a child, in the
parent's task commit, and return a child handle. A missing id SHALL be a deterministic lowercase
ULID with the `wf` prefix.

#### Scenario: Starting a child
- **WHEN** a parent starts `invoices.generate` without an id
- **THEN** a child run is created, linked to the parent's run, with an id stable across the
  parent's replays

### Requirement: Awaiting children
`child(type, input:)` SHALL start a child and return its result as `Success`, or `Failure` with the
child's error or cancellation.

#### Scenario: A child that faults
- **WHEN** an awaited child ends `faulted` with error type `validation`
- **THEN** `child` returns `Failure[:child_faulted, error]` with that error

### Requirement: Parent-close policy
Each child SHALL have a parent-close policy: `:terminate` (the default), `:request_cancel` or
`:abandon`. It SHALL apply when the parent closes.

#### Scenario: An abandoned child
- **WHEN** a parent starts a child with `parent_close: :abandon` and then completes
- **THEN** the child keeps running

#### Scenario: A terminated child
- **WHEN** a parent with an open child using the default policy is cancelled
- **THEN** the child is terminated
