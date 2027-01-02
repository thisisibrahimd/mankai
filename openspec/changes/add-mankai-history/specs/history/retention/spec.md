# Spec Delta

## Purpose

Lets applications and operators reclaim storage by pruning old versions by age and/or per-item version count while preserving the newest snapshot by default and keeping version numbers strictly monotonic forever.

## ADDED Requirements

### Requirement: Explicit prune bounds
`Recorder#prune(before: nil, keep_last: nil, preserve_latest: true, item: nil, item_type: nil, tenant_id: nil, all_tenants: false)` SHALL require at least one of `before:` (`Time`) or `keep_last:` (positive `Integer`), raising `ArgumentError` if neither is given or if conflicting filters (`item:` with `item_type:`, or `tenant_id:` with `all_tenants: true`) are passed.

#### Scenario: Missing prune bounds rejected
- **WHEN** `recorder.prune` is called with neither `before:` nor `keep_last:`
- **THEN** `ArgumentError` is raised and nothing is deleted

### Requirement: Combined AND semantics and preserve_latest
When only `before:` is given, versions with `created_at < before` SHALL be deleted (keeping the newest version per item when `preserve_latest: true`). When only `keep_last: N` is given, only the newest `N` versions per item SHALL remain. When both `before:` and `keep_last: N` are given, only versions matching BOTH (`created_at < before` AND outside the newest `N`) SHALL be deleted.

#### Scenario: Keep at least N versions even if old
- **WHEN** Document 7 has 5 versions all older than `before` and `prune(before:, keep_last: 2)` runs
- **THEN** versions 1, 2, and 3 are deleted, versions 4 and 5 remain, and `PruneResult` reports `deleted_count: 3, items_affected: 1`

#### Scenario: Preserve latest protects last remaining snapshot
- **WHEN** Document 7 has 3 versions all older than `before` and `prune(before:)` runs with default `preserve_latest: true`
- **THEN** versions 1 and 2 are deleted and version 3 remains

### Requirement: Monotonic version numbers survive pruning
Pruning SHALL NEVER decrement or reset an item's next version number, even when `preserve_latest: false` removes every historical version of that item.

#### Scenario: Recording after full prune
- **WHEN** Document 7 reaches version 5, all 5 versions are pruned with `preserve_latest: false`, and a new update is recorded
- **THEN** the new version has `version: 6`
