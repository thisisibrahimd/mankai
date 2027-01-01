# Spec Delta

## Purpose

Define the Writer, the only object that changes tuples: validation and failure precedence, atomic batches, stable upserts, backfills, bulk deletes, expiry cleanup, events, and joining the app's transactions.

## ADDED Requirements

### Requirement: Public Writer API and error mapping
The Writer SHALL expose exactly the eight signatures and results in design §4.8. `write` and `delete` flatten Arrays; `write_each` consumes lazily. Expected failures are `:too_many_tuples`, `:invalid_tuple` (including `:already_expired`), and `:conflicting_tuple` with documented payloads. Bad shape, ranges, or selectors raise `ArgumentError`; malformed references raise `InvalidRefError`. Database, unique, deadlock, lock-timeout, serialization, and busy errors propagate unchanged.

#### Scenario: Success counts
- **WHEN** `write("document:42#owner@user:alice")` succeeds
- **THEN** it returns `Success(WriteResult(inserted: 1, deleted: 0))`

#### Scenario: Failure and exception remain distinct
- **WHEN** one call contains a schema-invalid but well-formed tuple and another contains malformed reference text
- **THEN** the first returns `Failure[:invalid_tuple, tuple, reason]` and the second raises `InvalidRefError`

#### Scenario: Database exception is not a Failure
- **WHEN** the store raises a unique violation, deadlock, lock timeout, serialization failure, or busy exception
- **THEN** the same exception escapes the Writer and no success result is manufactured

#### Scenario: Invalid cleanup limit
- **WHEN** `delete_expired(limit: 0)`, a non-Integer, or `100_001` is called
- **THEN** `ArgumentError` is raised before the store is called

### Requirement: Validation and failure precedence
`write`, `delete`, and `transact` SHALL follow design §4.8’s exact precedence: count raw inputs before parse or deduplication (`max_write_size`, default 1_000); obtain one instant and parse all; validate inserts in input order with schema before expiry; then collapse duplicates keeping last and detect insert/delete key conflicts. Validation failures write nothing. Empty `transact` or `write()` returns zero Success without store access.

#### Scenario: Count precedes parsing and de-duplication
- **WHEN** 1_001 raw inputs include duplicates or malformed text and the default maximum is 1_000
- **THEN** the result is `Failure[:too_many_tuples, 1001]`, no parse or store call occurs, and de-duplication cannot make the call fit

#### Scenario: Parsing precedes schema Failure
- **GIVEN** an early insert is schema-invalid and a later input is malformed text
- **WHEN** the Writer processes the call
- **THEN** the malformed input raises `InvalidRefError` before the schema Failure can be returned and nothing is written

#### Scenario: Schema reason precedes expiry on one insert
- **WHEN** an insert is both disallowed by the schema and already expired
- **THEN** the result carries the schema validation reason, not `:already_expired`

#### Scenario: Expiry precedes conflict
- **WHEN** an already-expired, schema-valid insert has the same key as a delete
- **THEN** the result is `Failure[:invalid_tuple, tuple, :already_expired]` rather than `:conflicting_tuple`

#### Scenario: One invalid insert stops the atomic write
- **WHEN** `transact` inserts two valid tuples and one on a permission
- **THEN** the result is `Failure[:invalid_tuple, tuple, :not_a_relation]` and no tuple is written

#### Scenario: Empty transaction
- **WHEN** `transact` receives its default empty lists
- **THEN** it returns zero counts and the store receives no write call

### Requirement: Deletes skip schema validation
Deletes SHALL require only well-formed references and MUST NOT be checked against the current schema, so tuples the schema no longer allows can always be removed. Deleting a missing tuple is a successful no-op and contributes zero to `WriteResult#deleted`; only rows actually removed contribute one each.

#### Scenario: Orphan removed
- **GIVEN** a tuple whose relation or subject type was removed from the schema
- **WHEN** it is deleted
- **THEN** deletion succeeds and returns the actual removed-row count

#### Scenario: Missing tuple
- **WHEN** a well-formed but absent tuple is deleted
- **THEN** the result is `Success(WriteResult(inserted: 0, deleted: 0))`

### Requirement: Duplicate handling, sorted writes, and stable upserts
The Writer SHALL sort deduplicated insert and delete lists by `Tuple#key`; `store.write` deletes first. Sorting reduces, not eliminates, deadlocks. `inserted` counts deduplicated inputs, not affected rows. Every raw insert is validated before last-value duplicate collapse. Re-upsert replaces expiry in either direction while preserving original position and `created_at` where stored. See design §§4.4 and 4.8.

#### Scenario: Conflict after duplicate processing
- **WHEN** the same unique key occurs in both `insert` and `delete`
- **THEN** the result is `Failure[:conflicting_tuple, tuple]` and nothing is written

#### Scenario: Store receives deterministic lock order
- **WHEN** unsorted insert and delete inputs pass validation
- **THEN** a spy store receives each list sorted by `Tuple#key`, with duplicates removed by keeping the last insert

#### Scenario: Temporary becomes permanent
- **WHEN** a tuple with an expiry is written again without one
- **THEN** the stored tuple has no expiry and retains its original position and creation time

#### Scenario: Permanent becomes temporary
- **WHEN** a permanent tuple is written again with an expiry
- **THEN** the stored tuple expires at that time without moving to the end of `read`

#### Scenario: Earlier invalid duplicate is not hidden
- **WHEN** two inserts have one key, the first is already expired and the last is valid
- **THEN** validation returns the first insert's `:already_expired` Failure rather than silently discarding it

### Requirement: Atomic single-call writes
Each successful `write`, `delete`, or `transact` call SHALL make exactly one `store.write` call whose complete delete and insert lists are applied atomically. Internal SQL batches of 500 do not commit separately. If any store operation raises, a store-owned transaction rolls back every internal batch; if the store joined an app transaction, rollback remains the app's decision.

#### Scenario: Internal batch failure is atomic outside an app transaction
- **GIVEN** more than 500 valid inserts and a database exception injected into a later internal batch
- **WHEN** the store owns the transaction
- **THEN** the exception propagates and none of that public write's rows remain

#### Scenario: Joined batch failure follows the app
- **WHEN** the same failure occurs inside an app transaction that the app subsequently rolls back
- **THEN** the domain changes and every tuple batch roll back together

### Requirement: Backfills with write_each
`write_each` SHALL validate `batch_size` before enumeration, lazily process batches through `transact` rules, and return totals or the first validation Failure. Outside an app transaction, each batch commits before enumerating the next; inside one, all join it and Failure alone does not roll back. Documentation MUST cover partial commits, idempotent rerun, explicit rollback-on-Failure, and recommend large backfills outside request transactions. See design §4.8.

#### Scenario: Partial failure outside an app transaction
- **WHEN** the third batch contains an invalid tuple and no app transaction is open
- **THEN** batches one and two are committed, the result is that batch's `Failure`, and re-running after the fix is safe because writes are upserts

#### Scenario: App may commit earlier batches after Failure
- **WHEN** the third batch fails inside an app transaction and the app handles the `Failure` without raising before committing
- **THEN** batches one and two commit with the app transaction and no automatic rollback is claimed

#### Scenario: Documented rollback pattern
- **WHEN** the app instead raises its transaction's rollback control or an application exception on that `Failure`
- **THEN** the domain work and all earlier tuple batches roll back together

#### Scenario: Lazy batch size validation
- **WHEN** `write_each` receives `batch_size: 0` and an enumerable that would raise if enumerated
- **THEN** `ArgumentError` is raised and the enumerable is never touched

#### Scenario: Empty backfill
- **WHEN** the enumerable is empty
- **THEN** the result has zero totals, no store write occurs, and exactly one public-call write event is emitted

### Requirement: Whole-operation delete_all transaction
`delete_all` SHALL require exactly one selector before transaction or event, wrap the entire batch loop in one outer `store.transaction`, and call `store.delete_all(limit: delete_batch_size)` (default 1_000) until actual count is below the limit; exact multiples need a final probe. Selected-equals-deleted makes this safe. Batches commit together or join and roll back with the app; Memory only serializes and retains its no-rollback limit. Return total actual deletions. See design §4.8.

#### Scenario: User deleted in one atomic operation
- **GIVEN** a user has 2_500 matching tuples, including group memberships, and `delete_batch_size` is 1_000
- **WHEN** `delete_all(subject: user)` succeeds outside an app transaction
- **THEN** three non-empty batches run inside one store transaction, all 2_500 deletions commit together, unrelated `user:*` rows remain, and the result reports 2_500 deleted

#### Scenario: Exact batch multiple requires completion probe
- **GIVEN** exactly 2_000 matching rows and batches of 1_000
- **WHEN** delete-all runs
- **THEN** it performs the final probe that returns zero rather than assuming no matches remain after the second full batch

#### Scenario: No intermediate committed state
- **GIVEN** a concurrent reader is released by a Queue after the first delete batch but before the outer transaction commits
- **WHEN** it reads through another store handle
- **THEN** it sees the complete pre-delete state or blocks until commit and sees the complete post-delete state, never a committed partial delete

#### Scenario: Both or neither keywords
- **WHEN** `delete_all(object: doc, subject: user)` or `delete_all` is called
- **THEN** `ArgumentError` is raised before a transaction or event is started

#### Scenario: App rollback covers every batch
- **WHEN** several batches have run inside an app transaction that rolls back
- **THEN** every matching tuple remains and no partial count is returned as success

### Requirement: delete_all matching matrix
An object selector SHALL match every relation and subject on exactly that object. For subject selectors, an ordinary `Ref` matches the same namespace and id with plain and any subject relation but never the wildcard row; a wildcard `Ref` matches only the exact wildcard tuple; and a `SubjectSet` matches only that exact set. These predicates MUST be identical in memory and SQL and MUST be repeated in each SQL delete batch.

#### Scenario: Ordinary Ref
- **GIVEN** rows for `user:alice`, `user:alice#member`, `user:*`, and `user:bob`
- **WHEN** `delete_all(subject: Ref.parse("user:alice"))` runs
- **THEN** exactly the first two are deleted

#### Scenario: Wildcard Ref
- **WHEN** `delete_all(subject: Ref.wildcard("user"))` runs against the same fixture
- **THEN** only the exact `user:*` row is deleted

#### Scenario: SubjectSet
- **GIVEN** rows for `group:eng#member`, `group:eng#owner`, and `group:eng`
- **WHEN** `delete_all(subject: SubjectSet.parse("group:eng#member"))` runs
- **THEN** only the exact member-set row is deleted

### Requirement: Expiry cleanup result and renewal handling
`writer.delete_expired(limit: 1_000)` SHALL obtain `now` once and make one store cleanup call, returning `Success(actual_deleted_count)` for at most `limit` selected rows. It MUST NOT add replacements when concurrent renewal makes some selected rows ineligible, and MUST NOT report selected rather than affected rows. Scheduled callers may invoke the public operation again for later batches.

#### Scenario: Limited cleanup
- **WHEN** 1_500 tuples are expired and `delete_expired(limit: 1_000)` runs without concurrent renewal
- **THEN** the 1_000 ordered by oldest `(expires_at, insertion position)` are deleted and `Success(1000)` is returned

#### Scenario: Renewal reduces the actual count
- **GIVEN** two selected rows and one is renewed to permanent or later expiry before its guarded delete
- **WHEN** cleanup finishes
- **THEN** the renewed row survives, the result reports one deletion, and no third row is selected to fill the limit

### Requirement: Clock reads and one event per public writer
Public Writer calls SHALL read `now` at most once and exactly once for `write`, `delete`, `transact`, `write_each`, and `delete_expired`, reusing it across batches; `delete_all` reads none. Every public write emits exactly one `mankai.authz.write` event after the operation, never per batch, with whole-operation totals. Failure events carry the first failure Symbol and zero counts even after partial `write_each` commits; pre-instrumentation ArgumentErrors emit none. See design §§4.8 and 4.11.

#### Scenario: Backfill uses one instant and one event
- **GIVEN** three batches and a clock that changes on every call
- **WHEN** `write_each` succeeds
- **THEN** the clock is read once, every batch receives that instant, and one event carries the three-batch totals

#### Scenario: Multi-batch delete event
- **WHEN** `delete_all` removes 2_500 rows in three batches
- **THEN** exactly one event is published with `inserted: 0`, `deleted: 2500`, and no failure

#### Scenario: Expiry event
- **WHEN** cleanup actually deletes 17 rows
- **THEN** exactly one event has `inserted: 0`, `deleted: 17`, and no failure

#### Scenario: Partial backfill Failure event
- **WHEN** earlier `write_each` batches committed but a later batch returns `:invalid_tuple`
- **THEN** one event reports `failure: :invalid_tuple` and zero counts; the partial-commit hazard is documented rather than hidden by a rollback claim

### Requirement: Joining app transactions and retry scope
Writes on the app’s database SHALL join its open transaction, committing or rolling back with domain work; a Writer Failure alone MUST NOT roll it back. Dual-write docs MUST require explicit rollback or exception on Failure. Neither Writer nor Store retries unique, deadlock, serialization, lock-timeout, or busy errors inside app transactions. Any documented retry SHALL rerun the whole idempotent app transaction, never one batch; key sorting only reduces deadlocks. See design §4.8.

#### Scenario: Rolled-back domain write
- **WHEN** a document and its owner tuple are written in one transaction that rolls back
- **THEN** neither the domain row nor the tuple exists

#### Scenario: Failure without rollback
- **WHEN** a Writer call returns `Failure` and the app deliberately commits without raising
- **THEN** the app transaction's other work commits and the Writer does not claim otherwise

#### Scenario: Deadlock inside an app transaction
- **WHEN** the database raises a deadlock after earlier domain and tuple work in the caller's transaction
- **THEN** that exception propagates immediately and no internal retry re-executes only the tuple batch

#### Scenario: Documented top-level retry
- **WHEN** a documented retry handles a transient transaction failure
- **THEN** it reruns the complete idempotent domain-and-authz transaction from its beginning and warns that sorted writes can still deadlock
