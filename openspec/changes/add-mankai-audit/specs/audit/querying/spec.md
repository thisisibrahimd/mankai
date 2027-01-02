# Spec Delta

## Purpose

Lets operators and app code find audit events by actor, target, action, tenant and time, page through large results with cursors that may come from outside, and read the change history of one record.

## ADDED Requirements

### Requirement: Query filters
`Recorder#query` SHALL accept `chain_key`, `actor_type`, `actor_id`, `target_type`, `target_id`, `tenant_id`, `action`, `from`, `to`, `order`, `limit` and `cursor`. `action`/`actor_type`/`target_type` SHALL accept String or Symbol; `actor_id`/`target_id`/`tenant_id`/`chain_key` SHALL accept String or Integer (converted via `to_s`); wrong types or unknown keywords SHALL raise `ArgumentError`. Filters SHALL be ANDed, returning `Success(Page)` or `Failure(:invalid_cursor)`.

#### Scenario: Filter by actor
- **WHEN** `recorder.query(actor_type: "User", actor_id: "42")` is called
- **THEN** it returns `Success(page)` whose events all have actor User 42, and no such event is left out

### Requirement: Exact string matching
Equality filters SHALL compare Strings exactly, including letter case, on every supported database.

#### Scenario: Case matters
- **WHEN** events exist with `actor_type` `"User"` and `"user"` and the query uses `actor_type: "User"`
- **THEN** only the `"User"` events are returned

### Requirement: Action prefix filter
An `action` filter ending in `.*` SHALL match every action that starts with the text before `*` (`user.*` matches `user.updated` and `user.role.granted` but not `users.updated`). Any other value SHALL match exactly.

#### Scenario: Prefix match
- **WHEN** events `user.updated`, `user.role.granted` and `users.updated` exist and `query(action: "user.*")` is called
- **THEN** exactly the first two are returned

### Requirement: Time range filter
`from` SHALL be inclusive and `to` exclusive, compared with `occurred_at`; each SHALL be a `Time`, read in UTC. Other types SHALL raise `ArgumentError` with message `invalid from: must be a Time` or `invalid to: must be a Time`.

#### Scenario: Range bounds
- **WHEN** events occurred at 10:00, 11:00 and 12:00 UTC and the query uses `from:` 10:00 and `to:` 12:00
- **THEN** the events at 10:00 and 11:00 are returned

### Requirement: Ordering
Results SHALL be ordered by `occurred_at` then `id`, newest first by default; `order: :asc` SHALL reverse it. Any other value SHALL raise `ArgumentError` with message `invalid order: must be :asc or :desc`.

#### Scenario: Default newest first
- **WHEN** `query` is called without `order`
- **THEN** the first event in the page is the most recent

### Requirement: Page size
`limit` SHALL default to 100 and be an Integer from 1 to 1000; any other value SHALL raise `ArgumentError` with message `invalid limit: must be an Integer from 1 to 1000`.

#### Scenario: Limit too large
- **WHEN** `query(limit: 5000)` is called
- **THEN** `ArgumentError` is raised

### Requirement: Keyset pagination
A `Mankai::Audit::Page` SHALL have `events` (a frozen Array) and `next_cursor`, an opaque String when more matching events exist and nil otherwise. Passing `cursor: page.next_cursor` with the same filters and order SHALL return the following events, with no duplicates or omissions among events committed before the first call; events committed later may appear on later pages or be skipped.

#### Scenario: Walking all pages
- **WHEN** 250 matching events exist and pages of 100 are requested until `next_cursor` is nil
- **THEN** three pages hold 100, 100 and 50 distinct events

### Requirement: Invalid cursors are a Failure
Any non-nil cursor (including non-String values such as `false`) that does not decode (see design.md, Cursor) SHALL make `query` return `Failure(:invalid_cursor)` without querying the store, since cursors may come from request parameters.

#### Scenario: Tampered cursor
- **WHEN** `query(cursor: "garbage")` or `query(cursor: false)` is called
- **THEN** it returns `Failure(:invalid_cursor)`

### Requirement: Target history
`Recorder#history(target, limit: 100, cursor: nil)` SHALL resolve `target` with audit/recording rules and return the same Results as `query(target_type:, target_id:, order: :asc, limit:, cursor:)`. A nil target SHALL raise `ArgumentError` with message `history needs a target`; a target missing a valid non-empty `type` or `id` SHALL raise `InvalidEventError` starting `invalid target:` so it never broadens the query.

#### Scenario: History of a user
- **WHEN** user 7 was created, updated twice and viewed once
- **THEN** `history({type: "User", id: 7})` returns `Success(page)` with those 4 events, oldest first

#### Scenario: Incomplete target rejected
- **WHEN** `history({type: "User", id: nil})` or `history({})` is called
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid target:` and the store is not queried

### Requirement: Global chain filter
`chain_key:` SHALL match events by chain, so `query(chain_key: "__global__")` returns the events recorded without a tenant.

#### Scenario: Events without a tenant
- **WHEN** events exist with tenant `"acme"` and without a tenant
- **THEN** `query(chain_key: "__global__")` returns only those without a tenant

