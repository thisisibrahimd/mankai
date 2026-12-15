# Proposal

## Why

Phase 1 workflows are sequential: they can't run work in parallel, time-limit a block, call other
workflows, answer a request synchronously, or survive code changes and very long lifetimes
gracefully. These are the common features of every durable workflow system. Several of them
(parallel branches, task timeouts, subflows, suspend) are also required by the CNCF DSL in
phase 4.

## What Changes

- **Concurrency:** `async { … }` futures that run blocks of workflow code concurrently, with
  deterministic scheduling, plus `wait_all` and `wait_any`.
- **Cancellation scopes:**
  - `cancellation_scope { … }`
  - `with_timeout(seconds) { … }`, which interrupts the block abruptly, as the CNCF task timeout
    requires
  - `retrying(policy) { … }` for whole blocks
- **Child workflows,** awaited or abandoned, with parent-close policies.
- **Updates:** a signal that returns the workflow's reply to the caller, with validation.
- **Heartbeats** for long activities, a heartbeat timeout, cancelling activities that are already
  running, and async completion with secret tokens.
- **Versioning** with `patched?` and `deprecate_patch`.
- **Continue-as-new,** to keep histories bounded.
- **Local activities:** short steps that run inside the workflow task, still recorded.
- **A `Saga` helper** for compensations.
- **`suspend` and `resume`,** with the `suspended` status.
- **Extensibility:**
  - a `notify` hook for custom notifications that are published after commit and never on replay
  - a pluggable payload codec, for example for encryption at rest
  - interceptors (middleware) around workflow and activity execution
- **Memo and search attributes** on runs, filterable by `list`.

## Capabilities

### New Capabilities

- `workflows/concurrency`: futures, deterministic scheduling, `wait_all` and `wait_any`.
- `workflows/cancellation-scopes`: scoped cancellation, block timeouts and block retries.
- `workflows/child-workflows`: starting, awaiting and abandoning child workflows.
- `workflows/updates`: synchronous, validated requests to a running workflow.
- `workflows/heartbeats`: activity heartbeats, heartbeat timeouts, cancelling running activities,
  and async completion.
- `workflows/versioning`: changing workflow code safely while runs are open.
- `workflows/continue-as-new`: closing a run and continuing as a fresh one with the same id.
- `workflows/local-activities`: recorded short steps without a queue hop.
- `workflows/sagas`: registering and running compensations.
- `workflows/suspension`: pausing and resuming runs.
- `workflows/extensibility`: custom notifications, payload codecs and interceptors.
- `workflows/search`: memo and search attributes, and filtering by them.

### Modified Capabilities

None. Client methods for these features are specified in each capability.

## Impact

- `mankai-workflows`:
  - the engine: futures scheduler, scopes, commands and events
  - the client: `update`, `suspend`, `resume`, `complete_activity`, search filters
  - the test kit
- `mankai-workflows-sql`, in an additive migration:
  - a `workflow_updates` table
  - `suspended` on `workflow_open_runs`
  - `memo` and `search` columns on runs
  - `token_digest`, `heartbeat_at` and `heartbeat_details` on activities
- CLI: `suspend` and `resume`.
- Depends on `add-mankai-workflows`.
