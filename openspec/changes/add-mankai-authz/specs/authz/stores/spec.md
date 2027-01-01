# Spec Delta

## Purpose

Define the complete Store contract that every storage backend implements, its snapshot and pagination semantics, and the synchronized in-memory store used in tests and small apps.

## ADDED Requirements

### Requirement: Store signatures and argument types
A store SHALL expose exactly the 12 public operations and defaults in design §4.4, with no text/domain coercion. Validate argument types, required values and blocks, UTF-8, booleans, positive Integer limits, and selector/cursor rules before queries, mutations, or empty fast returns; normalize `now` with `getutc` or equivalent. Invalid input raises `ArgumentError`. Subject Arrays contain only Ref/SubjectSet values; insert/delete contain Tuples.

#### Scenario: Store arguments are not coerced
- **WHEN** a caller passes `"document:1"` as `object`, a Symbol as `relation`, a String as `now`, or a non-boolean `wildcard` or `expired` value
- **THEN** the store raises `ArgumentError` and issues no tuple query

#### Scenario: Invalid limit on an empty subject read
- **WHEN** `memberships([], now, limit: 0)` is called
- **THEN** it raises `ArgumentError` rather than returning an empty Array

#### Scenario: Missing transaction block
- **WHEN** `transaction` or `snapshot` is called without a block
- **THEN** `ArgumentError` is raised before storage is entered

### Requirement: Return values, empty results, and ordering
Store return types, concrete empty values, binary ordering, and post-filter/dedup limits SHALL match design §4.4 exactly. No match yields false, `[]`, zero, or an empty Page with nil cursor as appropriate, never a lone nil. Limited row reads return the globally first at-most-limit rows after merge, deduplication, filtering, and sorting. Binary order is unsigned UTF-8 bytes, never locale, normalization, case folding, or numeric-id order.

#### Scenario: Empty reads have concrete values
- **WHEN** an empty store is queried with every read method
- **THEN** `direct?` is false, the Array-returning methods return `[]`, and `read` returns an empty Page whose `next_cursor` is nil

#### Scenario: Binary subject order
- **GIVEN** live subjects `user:10`, `user:2`, `user:Alice`, and `group:eng#member`
- **WHEN** `subjects` returns them
- **THEN** their order is the unsigned UTF-8 byte order of namespace, id, and relation, not insertion or numeric-id order

#### Scenario: Stats order and empty state
- **WHEN** stats are collected for relations inserted in reverse order
- **THEN** the `Stat` values are ordered by namespace and then relation in binary order, and an empty store returns `[]`

#### Scenario: Limit follows global ordering
- **GIVEN** more matching rows than the requested limit across two subject chunks
- **WHEN** a row-returning read is limited
- **THEN** it returns no more than that many rows and they are the globally first rows after merging, de-duplicating, filtering, and sorting

### Requirement: Expiry at the store boundary
Authorization reads SHALL use supplied UTC `now`: `expires_at <= now` is expired; nil is permanent. Live reads ignore expired rows; `read(expired: true)` includes live and expired. `stats` classifies each row exactly once as live or expired, and `delete_expired` selects only non-nil expired rows. See design §§3.1 and 4.4.

#### Scenario: Expiry boundary
- **GIVEN** one tuple expiring exactly at `now`, one expiring one second later, and one permanent tuple
- **WHEN** reads run at `now`
- **THEN** the first is excluded, the latter two are included, and stats report one expired and two live rows

#### Scenario: Read including expired rows
- **WHEN** the same store is read with `expired: true`
- **THEN** the Page contains the expired and live tuples in normal insertion order

### Requirement: Exact subject matching for authorization reads
`direct?` SHALL follow design §4.4: exact triple unless `wildcard: true` with an ordinary Ref adds exact `ns:*`; wildcard Refs and SubjectSets stay exact. `memberships` adds exact `(ns,"*","")` only for ordinary Ref inputs; `objects_with` matches exactly the normalized triples supplied and infers no wildcards. SubjectSet inputs never infer wildcards. Wildcards never mean every id; ordinary Refs never mean every relation. Apply expiry, namespace/relation, and binary `after` as in §§3.5 and 4.4.

#### Scenario: Direct wildcard is an explicit alternative
- **GIVEN** only `document:1#viewer@user:*` exists
- **WHEN** `direct?` is called for `user:alice`
- **THEN** it returns false with `wildcard: false` and true with `wildcard: true`

#### Scenario: Wildcard input is exact
- **GIVEN** tuples for `user:*`, `user:alice`, and `group:eng#member`
- **WHEN** `memberships` or `objects_with` receives only `Ref.wildcard("user")`
- **THEN** only rows whose subject is exactly `user:*` match

#### Scenario: Subject-set input is exact
- **WHEN** the input is only `group:eng#member`
- **THEN** neither `group:eng#owner` nor `group:eng` nor a wildcard matches

#### Scenario: Object after uses binary id order
- **GIVEN** matching object ids `"2"`, `"10"`, and `"11"`
- **WHEN** `objects_with` is called with `after: "10"` and a limit of two
- **THEN** it returns `["11", "2"]`, because binary order is `"10"`, `"11"`, `"2"` and the limit is applied after filtering and ordering

### Requirement: Chunked subject reads
`memberships` and `objects_with` SHALL chunk normalized, deduplicated subject triples into at most 500 per query, not raw input count. Empty normalized input returns `[]` without SQL. Each nonempty chunk uses the requested limit and `after` where applicable; merge, deduplicate, binary-sort, then apply the global limit. Results MUST equal unchunked exact-subject evaluation. See design §§3.5 and 4.4.

#### Scenario: Empty subjects issue no query
- **WHEN** `memberships([], now, limit: 10)` and `objects_with("document", "viewer", [], now, after: nil, limit: 10)` run against SQL
- **THEN** both return `[]` and the query log contains no tuple SELECT

#### Scenario: Merged chunks retain global order
- **GIVEN** 1,200 input subjects, including plain refs, wildcard refs, and subject sets, with duplicate paths to the same objects
- **WHEN** `objects_with` runs with `limit: 50`
- **THEN** three chunk queries run and the result is the distinct first 50 ids in global binary order after `after`, not the order in which chunks completed

### Requirement: Explicit read filters
`read` SHALL AND every non-nil filter: object namespace, exact object, relation (alone or composed), and the design §3.1 subject predicate. Conflicts return an empty Page, not errors. Ordinary Ref subject filters match exact namespace/id with any relation but exclude wildcards; wildcard Ref and SubjectSet filters are exact. Raw `read` and `stats` apply no current-schema filter; engine and verify apply their own rules. See design §4.4.

#### Scenario: Conflicting filters are empty
- **WHEN** `read` is called with `namespace: "folder"` and `object: Ref.parse("document:1")`
- **THEN** it returns an empty Page without raising a filter-conflict error

#### Scenario: Read subject matching matrix
- **GIVEN** rows whose subjects are `user:alice`, `user:alice#member`, `user:*`, `user:bob`, and `group:eng#member`
- **WHEN** separate reads filter by ordinary `user:alice`, wildcard `user:*`, and `group:eng#member`
- **THEN** they return respectively only the first two, only the wildcard row, and only that exact set

#### Scenario: Raw reads do not apply schema drift filtering
- **GIVEN** a well-formed row whose relation or subject type is no longer allowed by the current schema
- **WHEN** `read` and `stats` run without an engine schema filter
- **THEN** the raw row and its group remain visible so reconciliation can find them

### Requirement: Portable cursor pages
`read` SHALL use ascending insertion position and the canonical decimal cursor, `limit+1` probe, numeric comparison, and `next_cursor` rules in design §4.4. Malformed or non-String cursors raise `ArgumentError` before storage; valid values beyond assigned positions return empty without overflow. `next_cursor` is the last returned position only when an extra match exists. Callers retain `now`, expiry mode, and filters across pages; `limit` MAY change.

#### Scenario: Extra row determines the cursor
- **GIVEN** four matching rows at positions 10, 11, 12, and 13
- **WHEN** `read` is called with `limit: 2` and `cursor: "10"`
- **THEN** it returns positions 11 and 12 and sets `next_cursor` to `"12"` because position 13 is the extra probe row, without returning positions 10 or 13

#### Scenario: Exactly one full page
- **GIVEN** exactly two matching rows
- **WHEN** `read` uses `limit: 2`
- **THEN** both are returned with `next_cursor: nil` because the `limit + 1` probe found no extra row

#### Scenario: Malformed cursors agree across stores
- **WHEN** memory and SQL stores receive each of `"0"`, `"01"`, `"-1"`, `"+1"`, `"1.0"`, `" 1"`, `"1 "`, `"1x"`, or Integer `1` as `cursor`
- **THEN** every case raises `ArgumentError` before storage access

#### Scenario: Very large valid cursor
- **WHEN** memory and SQL stores receive a canonical decimal String larger than their greatest assigned position and larger than a signed machine integer
- **THEN** both return an empty Page without numeric overflow, wrapping, or a driver exception

#### Scenario: Unchanged filters paginate without gaps
- **WHEN** a caller follows `next_cursor` with unchanged instant, expiry mode, and filters until `next_cursor` is nil
- **THEN** every matching insertion position appears at most once and no position greater than the last cursor is skipped

### Requirement: Atomic store writes and stable upsert position
`write` SHALL apply all deletes before inserts in one transaction, including internal batches, and return `WriteResult(inserted: insert.length, deleted: actual_rows_removed)`. Inputs are Writer-deduplicated and key-sorted; empty lists return zeros without row access. Upserts update only expiry, preserving position and `created_at`; new keys use UTC `now`; later delete/reinsert gets new identity. Stores do no schema validation and database exceptions propagate. See design §4.4.

#### Scenario: Upsert does not move a tuple
- **GIVEN** a tuple first written at `t1` between two other tuples
- **WHEN** it is upserted at `t2` with a different expiry
- **THEN** its original cursor position and `created_at`, where stored, remain those of `t1`, only the expiry changes, and later cursor pages do not duplicate or omit its neighbours

#### Scenario: Delete and reinsert moves a tuple
- **WHEN** a key is deleted in one operation and inserted again in a later operation
- **THEN** it receives a later insertion position and a new `created_at`

#### Scenario: Empty store write
- **WHEN** `write(insert: [], delete: [], now: now)` is called
- **THEN** it returns zero counts and performs no tuple row read or mutation

### Requirement: Store delete batches
One `delete_all` call SHALL select at most one insertion-ordered batch and guarantee selected-equals-deleted through locking or serialization, returning actual affected count. Exactly one selector is required; object matches all relations on that object and subject uses the §3.1 matrix. `delete_expired` selects at most `limit` in `(expires_at,insertion_position)` order, repeats its guard, lets renewed rows survive without backfill, and returns actual deletions. See design §4.4.

#### Scenario: Store delete requires one selector
- **WHEN** `delete_all` receives both `object` and `subject`, or neither, at the Store API
- **THEN** it raises `ArgumentError` before selecting any ids

#### Scenario: Bulk-delete subject matrix
- **GIVEN** the five subject forms from the read-filter matrix
- **WHEN** separate `delete_all(subject:)` calls use ordinary `user:alice`, wildcard `user:*`, and `group:eng#member`
- **THEN** they delete respectively the plain and any-relation alice rows only, the exact wildcard row only, and the exact subject-set row only

#### Scenario: Bulk-delete batches use insertion order
- **GIVEN** more matching rows than the delete limit
- **WHEN** the first `delete_all` batch is selected in memory and SQL
- **THEN** both select the numerically earliest insertion positions and delete no row outside that selected batch

#### Scenario: Expiry cleanup has deterministic ties
- **GIVEN** multiple rows with the same oldest expiry and a later-expired row
- **WHEN** `delete_expired` uses a limit smaller than the number expired
- **THEN** ties are deleted by numeric insertion position and the returned count is the number actually removed

#### Scenario: Renewed selection does not backfill the batch
- **GIVEN** a row selected for expiry cleanup is renewed before its delete guard runs
- **WHEN** the guarded delete affects zero rows
- **THEN** that call returns zero for the row and does not select an additional row beyond the original limit

### Requirement: Snapshots, transaction values, and one clock instant
Every nonempty Checker read and listed CLI read (`check`, `expand`, `tuples`, `doctor`, read-only `verify`) SHALL use one clock read and one logical snapshot around the complete operation; delegated CLI reads reuse Checker’s pair. Empty `check_many` uses neither. `snapshot` and `transaction` return block values and propagate exceptions, joining same-connection app transactions where supported. Raw reads need caller snapshots; SQL rollback ownership follows design §§4.4 and 5.4.

#### Scenario: One instant throughout a public read
- **GIVEN** a clock that would return a different instant on each call
- **WHEN** a check makes several store reads
- **THEN** the clock is called once, every read receives that same UTC Time, and the whole check enters one snapshot

#### Scenario: Snapshot block value and exception
- **WHEN** a snapshot block returns an arbitrary object and another snapshot block raises a sentinel exception
- **THEN** the first snapshot returns that object and the second raises the identical exception

#### Scenario: Single-page and delegated CLI reads also snapshot
- **WHEN** `doctor`, single-page `tuples`, or CLI `check` obtains its result
- **THEN** the complete command has one clock instant and one logical snapshot, and CLI `check` uses the Checker's pair rather than nesting another pair

#### Scenario: Concurrent write during a snapshot
- **WHEN** a concurrent writer commits or becomes runnable between two reads in one snapshot
- **THEN** both reads observe the same authorization state and the writer is visible only to a later snapshot

### Requirement: Raw pages and multi-page CLI snapshots
A raw `read` call SHALL provide only the consistency of its own page. Callers paging through the raw `Page` API MUST hold `store.snapshot` around the entire pagination loop when they need one stable listing. `hanami authz tuples --all` and read-only `hanami authz verify` SHALL each obtain one `now` and hold one such snapshot across all pages, cursor probes, schema checks, and output. Read-only verify MUST use `expired: true`; changing filters or the instant between pages is forbidden.

#### Scenario: Export is one snapshot
- **GIVEN** more than one page of tuples and a writer paused by a Queue between two page reads
- **WHEN** the writer commits during `tuples --all`
- **THEN** the export contains only the state of its initial snapshot, with no duplicates or gaps caused by that commit

#### Scenario: Verify is one read-only snapshot
- **WHEN** read-only verify scans multiple pages while a concurrent write is released by a latch
- **THEN** every page uses the original snapshot and instant, verify deletes nothing, and its findings describe one state

### Requirement: Memory store synchronization and rollback limits
`Stores::Memory` SHALL use both indexes under one reentrant Monitor (design §4.4). Every public call, including empty or no-op, synchronizes; snapshot, write, and transaction hold it for their complete blocks, serializing nested multi-batch operations. Transaction returns block values and propagates exceptions but cannot roll back earlier mutations; docs MUST state this and require transactional stores for rollback. Upsert position is stable and cursor sequence comparisons are numeric.

#### Scenario: Reentrant whole-operation synchronization
- **WHEN** a memory transaction calls public reads and mutations while another thread attempts a write
- **THEN** the nested calls do not deadlock and the other thread cannot observe an intermediate batch

#### Scenario: No half a write
- **GIVEN** several threads checking and listing through snapshots
- **WHEN** a writer applies deletes and inserts under the Monitor
- **THEN** every reader sees either the complete pre-write state or the complete post-write state

#### Scenario: Memory cannot roll back
- **WHEN** a block mutates one tuple and then raises
- **THEN** the identical exception propagates, the earlier mutation remains, and the documentation does not claim transactional rollback

### Requirement: Shared store examples and deterministic concurrency
The gem SHALL ship opt-in RSpec shared examples `"a mankai-authz store"` (`mankai/authz/testing/store_examples`) and an opt-in Minitest contract module `Mankai::Authz::Testing::StoreContract` (`mankai/authz/testing/store_contract`) covering the complete value-level Store contract in design §§4.4 and 4.14. Hosts define fresh `let(:store)` and same-storage `let(:new_store)` in RSpec (or `build_store` / `new_store` in Minitest); only physical query counts may be adapter-specific. Concurrency examples use Queues or latches, never sleeps, distinguish serialized from committed-MVCC writers, and require identical repeated reads with writes visible only in later snapshots.

#### Scenario: Third-party store
- **WHEN** an app writes its own store and runs `it_behaves_like "a mankai-authz store"` or includes `Mankai::Authz::Testing::StoreContract`
- **THEN** the complete value-level contract is exercised without depending on a particular database

#### Scenario: Latched snapshot writer
- **GIVEN** a snapshot has completed its first read and a writer thread is waiting on a release latch
- **WHEN** the example releases the writer according to the store's serialized-writer or committed-writer rule and performs the second read before leaving the snapshot
- **THEN** no sleep is needed, the two reads agree, and a later snapshot observes any committed write
