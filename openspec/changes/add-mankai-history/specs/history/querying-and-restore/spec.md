# Spec Delta

## Purpose

Lets applications inspect an item's version timeline, reconstruct state at any timestamp, diff arbitrary versions, produce secret-safe restore/undo plans, and query versions across items or logical transactions with fail-closed tenant isolation.

## ADDED Requirements

### Requirement: Fail-closed tenant scoping
Every read, diff, restore, undo, and query method SHALL resolve `tenant_id` with explicit `.nil?` fallback (`tenant_id.nil? ? context.current.tenant_id : tenant_id`), rejecting `false`, `""`, `"__global__"`, or invalid values with `ArgumentError`, and scope to `scope_key = resolved.nil? ? "__global__" : resolved`. Only `query` and `prune` SHALL accept `all_tenants: true` (raising `ArgumentError` if combined with `tenant_id:`).

#### Scenario: Tenant isolation on read
- **WHEN** tenant `"acme"` and tenant `"beta"` both have Document 1 and code runs in `"acme"` context
- **THEN** `versions({type: "Document", id: 1})` returns only `"acme"` versions

#### Scenario: Empty or false tenant_id rejected
- **WHEN** `versions(doc, tenant_id: "")` or `versions(doc, tenant_id: false)` is called inside tenant `"acme"`
- **THEN** `ArgumentError` is raised and the store is not queried

### Requirement: Item version lookup and pagination
`versions(item, tenant_id: nil, order: :desc, limit: 50, cursor: nil)` SHALL validate Ruby arguments before decoding `cursor`, returning `Success(Page)` ordered by `version` (`:desc` or `:asc`, `limit` 1..1000) or `Failure(:invalid_cursor)` on any invalid/non-`"ver"` cursor (including `false`). `fetch(item, version:)` and `latest(item)` SHALL return `Success(Version)` or `Failure(:not_found)`.

#### Scenario: Walking item versions with keyset cursor
- **WHEN** Document 7 has 120 versions and `versions(doc, limit: 50)` is paginated until `next_cursor` is nil
- **THEN** three pages return 50, 50, and 20 distinct versions in descending version order

#### Scenario: Invalid cursor returns Failure
- **WHEN** `versions(doc, cursor: false)` or `versions(doc, cursor: "garbage")` is called
- **THEN** it returns `Failure(:invalid_cursor)` without querying the store

### Requirement: Point-in-time reconstruction
`at(item, time:, tenant_id: nil)` SHALL validate `time.is_a?(Time)` (else `ArgumentError`) and return `Success(Version)` for the latest version with `created_at <= time` ordered by `(created_at DESC, version DESC)`, or `Failure(:not_found)` if no version existed at or before `time`.

#### Scenario: State before and after destroy
- **WHEN** Document 7 was created at 10:00, updated at 11:00, and destroyed at 12:00
- **THEN** `at(doc, time: 11:30)` returns version 2, `at(doc, time: 12:30)` returns version 3 with `destroyed? == true` and `state: nil`, and `at(doc, time: 09:00)` returns `Failure(:not_found)`

### Requirement: Cross-version diff
`diff(item, from:, to:, tenant_id: nil)` SHALL require positive Integer `from` and `to` (else `ArgumentError`), fetch both versions (returning `Failure(:not_found)` if either is missing), and return `Success(Diff)` with sorted `changes`, pairwise-disjoint `added`/`removed`/`changed` key arrays, and combined `redacted_fields`.

#### Scenario: Comparing version 1 and version 3
- **WHEN** version 1 has `{"title" => "A", "tag" => "x"}` and version 3 has `{"title" => "B", "author" => "Ada"}`
- **THEN** `diff(doc, from: 1, to: 3)` returns `Success(diff)` with `added: ["author"]`, `removed: ["tag"]`, `changed: ["title"]`

### Requirement: Secret-safe restore and undo plans
`restore_attributes(item, version:, tenant_id: nil)` SHALL return `Failure(:not_found)` if missing, `Failure(:destroyed)` if that version is a destroy (`state: nil`), or `Success(RestorePlan)` whose frozen `attributes` omits every key in `version.redacted_fields` and lists them in `skipped_redacted_fields`. `undo_attributes(item)` SHALL return `Failure(:cannot_undo)` when latest is version 1, else delegate to `restore_attributes` for `latest.version - 1`.

#### Scenario: Restoring skips redacted fields
- **WHEN** version 2 has `state: {"email" => "a@b.com", "password_digest" => "[REDACTED]"}` and `redacted_fields: ["password_digest"]`
- **THEN** `restore_attributes(user, version: 2)` returns `Success(plan)` with `plan.attributes == {"email" => "a@b.com"}` and `plan.skipped_redacted_fields == ["password_digest"]`

#### Scenario: Undoing version 1, pruned prior version, or prior destroy
- **WHEN** `undo_attributes` is called on a version-1 item, an item whose `latest - 1` was pruned, or an item whose `latest - 1` is a destroy
- **THEN** it returns `Failure(:cannot_undo)`, `Failure(:not_found)`, and `Failure(:destroyed)` respectively

### Requirement: Cross-item and transaction queries
`query(tenant_id: nil, all_tenants: false, item_type: nil, item_id: nil, event: nil, actor_type: nil, actor_id: nil, transaction_id: nil, from: nil, to: nil, order: :desc, limit: 50, cursor: nil)` SHALL apply inclusive `from` (`>=`) and exclusive `to` (`<`), reject empty-string or invalid filters with `ArgumentError`, and return `Success(Page)` ordered by `(created_at, id)` using `"ts"` cursors or `Failure(:invalid_cursor)`. `transaction_versions` SHALL return versions oldest first.

#### Scenario: Listing versions of one logical transaction
- **WHEN** 3 items are versioned inside `scope.with_transaction` with id `tx_1`
- **THEN** `transaction_versions("tx_1")` returns `Success(page)` with all 3 versions ordered by `created_at, id` ascending
