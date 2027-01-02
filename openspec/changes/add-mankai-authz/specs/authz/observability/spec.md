# Spec Delta

## Purpose

Define the notification events mankai-authz publishes, so apps can monitor denials, limits and writes without exposing personal data in event payloads.

## ADDED Requirements

### Requirement: Event registration and exact payload keys
The Instrumenter SHALL declare `EVENTS = %i[check expand lookup write].freeze`, register the documented events thread-safely before use (in `ProviderSource#prepare` when a bus is present), and publish only the documented result fields and millisecond timing.

#### Scenario: Event registration and payload contract
- **WHEN** an Instrumenter is constructed or any instrumented operation completes
- **THEN** the following registration, key-set and aggregation contract applies:
`Mankai::Authz::Instrumenter.new(bus)` SHALL register all four event ids up front under an instance `Mutex`, before any check or write: `mankai.authz.check`, `mankai.authz.expand`, `mankai.authz.lookup` and `mankai.authz.write` (documented 1:1 in `gems/mankai-authz/README.md`). Every published payload SHALL contain `time`, a non-negative Numeric number of milliseconds measured with `Process::CLOCK_MONOTONIC`. Successful payloads have exactly the following key sets; no other keys are permitted:

| Event | Exact success payload keys | Result values |
|---|---|---|
| `check` | `namespace`, `permission`, `count`, `allowed`, `reasons`, `time` | `count` objects checked, `allowed` Decisions allowed, and a Hash mapping each denial reason Symbol to its count |
| `expand` | `namespace`, `permission`, `time` | The expanded object's namespace and requested permission |
| `lookup` | `namespace`, `permission`, `count`, `complete`, `time` | `count` is `ids.length`; `complete` is the Lookup's Boolean completeness |
| `write` | `inserted`, `deleted`, `failure`, `time` | Aggregate operation totals and nil on success, or the expected Failure's first Symbol |

`namespace` and `permission` are Strings. For a successful check, `allowed + reasons.values.sum == count`; allowed Decisions do not add a nil reason. A single check has `count: 1`. One public call publishes one event: `check_many` does not publish per object, `write_each` and bulk deletes do not publish per batch, and lookup's internal checks do not publish `check` events.

#### Scenario: All events registered before use
- **WHEN** an Instrumenter is constructed with a spy bus and no operation has run
- **THEN** exactly the four documented ids have each been registered once and an app can subscribe before the first operation

#### Scenario: Single allowed check
- **WHEN** one allowed check completes
- **THEN** the payload has exactly `[:namespace, :permission, :count, :allowed, :reasons, :time]`, with count 1, allowed 1, reasons `{}` and a non-negative millisecond time

#### Scenario: check_many totals
- **WHEN** `check_many` checks 5 objects and 2 are allowed, with two `:no_path` denials and one `:limit` denial
- **THEN** one check event has `count: 5`, `allowed: 2`, `reasons: {no_path: 2, limit: 1}`, the exact success key set and no per-object events

#### Scenario: Empty check_many
- **WHEN** `check_many` receives an empty Array with valid subject coercion and permission-name syntax
- **THEN** it returns `{}`, skips namespace-local resolution, reads no clock or snapshot, and publishes one check event with `namespace: ""`, the normalized permission String, `count: 0`, `allowed: 0`, `reasons: {}` and the exact success key set

#### Scenario: Lookup does not double count
- **WHEN** a lookup checks 20 candidates and returns 7 ids with `complete: false`
- **THEN** exactly one lookup event has `count: 7`, `complete: false` and the exact success key set, and no check events are published for its internal evaluations

#### Scenario: Write and cleanup totals
- **WHEN** `write_each` commits 1_200 unique inserts in three batches and `delete_expired` later returns `Success(25)`
- **THEN** each public call emits one write event; their totals are `inserted: 1200, deleted: 0, failure: nil` and `inserted: 0, deleted: 25, failure: nil`, respectively, with exact success key sets

#### Scenario: Empty write totals
- **WHEN** `transact(insert: [], delete: [])` returns without touching the store
- **THEN** one write event still reports `inserted: 0`, `deleted: 0`, `failure: nil` and a millisecond time

### Requirement: Expected write failures
An expected Writer `Failure` (including `:too_many_tuples`) SHALL publish one write event with `inserted: 0`, `deleted: 0`, `failure` set to the Failure's first element, `time` in milliseconds, and no `exception_class`. The original dry-monads result SHALL be returned unchanged. This payload describes the rejected operation, not any earlier batches documented by `write_each` as already committed.

#### Scenario: Invalid tuple
- **WHEN** a write returns `Failure[:invalid_tuple, tuple, :already_expired]`
- **THEN** the write event has exactly `[:inserted, :deleted, :failure, :time]`, values `0`, `0` and `:invalid_tuple` for the first three, and no exception key

#### Scenario: Conflicting tuple
- **WHEN** a transaction returns `Failure[:conflicting_tuple, tuple]`
- **THEN** its one write event has `failure: :conflicting_tuple` and zero inserted and deleted counts

### Requirement: Exception payloads contain only the class name
Raised operations (`StandardError`) SHALL publish only timing and the exception class name in addition to normal fields (publishing after `yield` rather than wrapping in `rescue Exception`, avoiding double-publication on subscriber errors), then re-raise; pre-instrumentation validation publishes nothing.

#### Scenario: Exception publication contract
- **WHEN** an instrumented block raises or argument validation fails
- **THEN** this exact publication and propagation contract applies:
If an instrumented operation raises a `StandardError` (including a lazy batch-`k` `InvalidRefError` inside `write_each`), the Instrumenter SHALL publish one event with `time` and `exception_class`, the exception class name as a String, then re-raise the original exception unchanged. The exception payload's exact keys are the event's normal keys plus `exception_class`: unresolved `allowed`, `reasons`, `count`, `complete`, `inserted` and `deleted` result fields are nil rather than fabricated totals; `failure` remains nil. The payload MUST NOT contain the exception object, exception message, `exception`, `message`, `backtrace`, object, subject, tuple or ids. Pre-instrumentation argument coercion, parsing (including step-2 `InvalidRefError` in `write`/`delete`/`transact`), and schema-name validation happen before instrumentation, so those failures publish nothing.

#### Scenario: Store exception with sensitive message
- **WHEN** a store raises `RuntimeError, "failed for user:alice document:42"` during a check
- **THEN** the same exception reaches the caller, and the check payload has exactly the check keys plus `exception_class`, `exception_class == "RuntimeError"`, nil unresolved results, no exception object or message, and no string containing `user:alice`, `document:42` or `alice`

#### Scenario: Write exception
- **WHEN** a store raises during `writer.write`
- **THEN** the write payload has exactly `[:inserted, :deleted, :failure, :time, :exception_class]`, nil inserted, deleted and failure values, and the original exception is re-raised

#### Scenario: Invalid reference before instrumentation
- **WHEN** `check` is called with subject `"user:a b"` or an unknown permission
- **THEN** `InvalidRefError` or `UnknownPermissionError` is raised and no event is published

### Requirement: No identifiers in payloads
Event payloads MUST NOT carry object or subject ids, id Arrays, Refs, SubjectSets, Tuples, domain objects, raw cache keys, exception messages or SQL. Payload inspection specs MUST assert exact key sets and inspect string-bearing fields for id-bearing values; they MUST NOT assert that a number such as `42` occurs nowhere, because legitimate counts may equal it. Namespace, permission, reason and exception-class strings are allowed; numeric counts and Boolean completeness are allowed.

#### Scenario: Count may equal an id
- **WHEN** a lookup for `user:alice` and namespace `document` returns 42 ids
- **THEN** its payload has exactly the lookup success keys and `count: 42`, contains no `ids` key or id-bearing String, and the test does not fail merely because the numeric count is 42

#### Scenario: Exact key and String inspection across events
- **WHEN** checks, an expand, a lookup and writes operate on `user:alice` and `document:42`
- **THEN** every payload has exactly its documented success or exception key set, none of its String values contains `alice`, `user:alice` or `document:42`, and no value is a Ref, Tuple, domain object or exception object

### Requirement: Null instrumenter and bus discovery
`Instrumenter::NULL` SHALL run and return the wrapped block's result without requiring a bus or publishing anything. When the provider's `notifications_key` exists in the target container during `prepare`, it SHALL build one bus-backed Instrumenter (registering all four events up front); when that key is absent it SHALL use `Instrumenter::NULL`, with no container `KeyError` and no change to authorization or write results. Event registration happens only for a present bus.

#### Scenario: Bus present
- **WHEN** the provider prepares and starts with a dry-monitor bus at its configured key and a subscriber is registered after `prepare`
- **THEN** subsequent checks and writes publish the documented events to that bus with exact key sets

#### Scenario: Bus absent
- **WHEN** an Engine is built without an instrumenter or a provider prepares and starts without its notifications component
- **THEN** checks, lookups and writes return the same results as with a bus, no event registration or publication is attempted, and no `KeyError` is raised
