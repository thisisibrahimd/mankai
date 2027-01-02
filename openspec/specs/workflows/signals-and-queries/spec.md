# workflows/signals-and-queries Specification

## Purpose

Lets code outside a workflow send it durable, declared signals and read its state through
read-only queries.

## Requirements

### Requirement: Declared signals
A workflow SHALL declare each signal it accepts, optionally with a data schema. Sending an
undeclared signal or invalid data SHALL be refused before anything is recorded.

#### Scenario: An undeclared signal
- **WHEN** a caller sends `:approved` to a workflow that doesn't declare it
- **THEN** `signal` returns `Failure(:unknown_signal)`

#### Scenario: Invalid signal data
- **WHEN** a caller sends `:approved` with data that fails the declared schema
- **THEN** `signal` returns `Failure[:invalid_data, errors]`

### Requirement: Signals are durable
A signal SHALL be recorded in the run's history, with a lowercase ULID signal id prefixed `sig`,
before `signal` returns `Success`. A workflow task SHALL be enqueued in the same transaction.

#### Scenario: A crash just after sending
- **WHEN** `signal` returns `Success` and every process then crashes
- **THEN** the signal is still delivered when the workflow next runs

### Requirement: Signals are buffered and ordered
Signals that arrive before the workflow waits for them SHALL be kept. Each `wait_for` SHALL take the
oldest unconsumed signal of that name.

#### Scenario: A signal that arrives early
- **WHEN** `:approved` arrives while the workflow is still running an earlier activity
- **THEN** a later `wait_for(:approved)` returns it immediately

### Requirement: Waiting for signals with a timeout
`wait_for(name, timeout:)` SHALL return the signal, or `nil` once the timeout passes.
`wait_for_any(*names, timeout:)` SHALL return the first of several signals, together with its name.

#### Scenario: Timing out
- **WHEN** a workflow calls `wait_for(:approved, timeout: 60)` and nothing arrives
- **THEN** it returns `nil` after 60 seconds

#### Scenario: Choosing between signals
- **WHEN** a workflow calls `wait_for_any(:approved, :rejected, timeout: 3600)` and `:rejected`
  arrives
- **THEN** it returns the `:rejected` signal with its name and data

### Requirement: Signals to closed runs are refused
Signalling a workflow whose runs are all closed, or that doesn't exist, SHALL fail without
recording anything.

#### Scenario: Signalling a completed workflow
- **WHEN** a caller signals a workflow whose latest run completed
- **THEN** `signal` returns `Failure(:closed)`

### Requirement: Signal-with-start
`signal_with_start` SHALL start the workflow if it has no open run, then deliver the signal, in
one transaction.

#### Scenario: The first item added to a cart
- **WHEN** `signal_with_start` sends `:item_added` to `cart-42`, which has no open run
- **THEN** a run starts, and its history contains `SignalReceived` for `:item_added`

### Requirement: Read-only queries
A query SHALL return a value computed by the workflow's query handler, after replaying the run's
committed history. It SHALL change no state and record nothing.

#### Scenario: Asking for status
- **WHEN** a caller queries `:status` on a run waiting for login
- **THEN** it receives `Success("waiting for login")`
- **AND** the history length is unchanged

#### Scenario: An unknown query
- **WHEN** a caller queries a name the workflow doesn't declare
- **THEN** it receives `Failure(:unknown_query)`
