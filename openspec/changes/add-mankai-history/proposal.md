# Proposal

## Why

Hanami 3 applications that manage editable business records — documents, contracts, product
catalogs, settings, invoices, or CMS content — frequently need record-level version history:
viewing every revision of a record, comparing any two versions side by side, reconstructing a
record's exact attributes at a past timestamp, undoing accidental edits, and pruning old revisions
without losing version numbering. Security audit logs (`mankai-audit`) solve a different problem:
they are append-only, cryptographically chained action logs that forbid mutation and are not built
for snapshotting full entity states, point-in-time reconstruction, safe secret-excluding restores,
or per-record version caps.

`mankai-history` and `mankai-history-sql` give Hanami apps explicit, container-injected,
multi-tenant-aware record versioning and time-travel with zero ORM callbacks, zero monkey patching,
and safe secret-aware restoration across SQLite, PostgreSQL, MySQL 8+, and MariaDB.

## What Changes

- **New gem `mankai-history`** (storage-agnostic, zero Hanami runtime dependency):
  - **Immutable value objects & IDs:** `Version`, `Item`, `Actor`, `Context`, `Diff`,
    `RestorePlan`, `Page`, `PruneResult`, and `Cursor` (`Data.define`, deeply frozen), with
    `ver_`-prefixed lowercase ULIDs (`VERSION_ID`) and `htx_`-prefixed logical transaction IDs
    (`TRANSACTION_ID`) via `mankai-id`.
  - **Per-type tracking policies & normalization:** Immutable `TypePolicy` configuration per
    `item_type` (`only:`, `except:`, `redact:`, `skip_unchanged:`), strict UTF-8
    and NUL validation, JSON normalization (with `BigDecimal#finite?` and depth-32 cycle protection),
    case-insensitive secret redaction tracking `redacted_fields`, payload byte limits, and pure
    `Mankai::History.diff`.
  - **Explicit `Recorder` API (`Deps["history.recorder"]`):** Explicit `record_create`,
    `record_update`, `record_destroy`, and `record_restore` methods with optional optimistic
    concurrency (`expected_version:` returning `Failure(:version_conflict)`), fail-closed
    multi-tenant scoping (`scope_key = tenant_id.nil? ? "__global__" : tenant_id`), and `Dry::Monads::Result`
    outcomes.
  - **Querying, time-travel, diffing & secret-safe restore:** `versions`, `fetch`, `latest`,
    `at(item, time:)` point-in-time lookup, `diff(item, from:, to:)` across any two versions,
    `restore_attributes` / `undo_attributes` returning a `RestorePlan` that automatically omits
    redacted fields, `transaction_versions` for grouped multi-record edits, and cross-item `query`
    with keyset pagination.
  - **Explicit retention & compaction:** `Recorder#prune` supporting age cutoffs (`before:`),
    per-item version caps (`keep_last:`), and `preserve_latest: true` (default) while preserving
    monotonic version numbers for future writes.
  - **Context propagation & Hanami-free middleware:** Fiber-local `ContextScope` (single fixed
    `Fiber[:mankai_history_contexts]` map, `with`, `update`, `with_transaction`) and an immutable,
    Hanami-free Rack `Middleware` accepting `scope:` (`ContextScope` or lazy callable).
  - **Pluggable `Store` contract & `Stores::Memory`:** Thread-safe in-memory store for tests and
    development, plus dual RSpec (`store_examples.rb`) and Minitest (`store_contract.rb`) contract
    suites and assertion/matcher helpers.
  - **Hanami provider, CLI, and notifications:** `ProviderSource` (`from: :mankai_history,
    source: :history`) with `prepare`, retry-safe `start`, and `stop`, `hanami history` CLI
    (`install`, `prune`), and pre-registered `mankai.history.{record,prune}` notifications that
    never leak record states or changes.
- **New gem `mankai-history-sql`** (PostgreSQL, MySQL 8+, MariaDB, SQLite):
  - **Two-table SQL schema & atomic sequencing:** `<prefix>versions` and `<prefix>item_heads`
    using 100% Sequel DSL, shared `db.transaction` participation, per-item head-row locking
    (`SELECT ... FOR UPDATE` on PostgreSQL/MySQL/MariaDB, write lock on SQLite), monotonic version
    preservation across prunes, exact binary collations, and Trilogy UTF-8 string normalization.
  - **Reversible migrations & diagnostics:** Pure-Ruby zero-`eval` `Migration.apply`, strict
    `table_prefix`/`migration_dsl`/`gateway` validation, `hanami history install` hook, optional
    PostgreSQL RLS compatibility via `scope_key`, structured SQLite busy-handler warnings, and
    `Hanami::Diagnostics::MissingTables`.

## Capabilities

### New Capabilities

- `history/version-model`: immutable `Version`, `Item`, `Actor`, `Diff`, `RestorePlan`, `ver_`
  ULIDs, value normalization, redaction tracking, and deep-freeze invariants.
- `history/policies`: per-`item_type` tracking policies (`only`, `except`, `redact`,
  `skip_unchanged`) and `Mankai::History.diff`.
- `history/recording`: `Recorder` construction, `record_create`, `record_update`,
  `record_destroy`, `record_restore`, `expected_version` conflict handling, error hierarchy, and
  thread safety.
- `history/context`: `Context`, Fiber-local `ContextScope` (`with`, `update`, `with_transaction`
  with `htx_` ULIDs), and Hanami-free immutable Rack `Middleware`.
- `history/querying-and-restore`: `versions`, `fetch`, `latest`, `at`, `diff`,
  `restore_attributes`, `undo_attributes`, `transaction_versions`, `query` keyset pagination, and
  fail-closed tenant scoping.
- `history/retention`: explicit `prune` by timestamp and/or `keep_last` with `preserve_latest`
  and monotonic version preservation.
- `history/store-interface`: pluggable `Store` contract and thread-safe `Stores::Memory`.
- `history/provider-and-cli`: `dry-system` `ProviderSource` lifecycle, slices, and `hanami history`
  CLI (`install`, `prune`).
- `history/notifications`: `mankai.history.record` and `mankai.history.prune` notifications with
  monotonic timing, `StandardError`-only handling, and secret-free payloads.
- `history/testing`: RSpec block matcher, Minitest assertions, and dual RSpec/Minitest store
  contract suites.
- `history-sql/store`: 4-database `SQL::Store`, shared transactions, per-item locking, Trilogy
  UTF-8 normalization, exact collations, SQLite warning, and SQL `prune`.
- `history-sql/migration`: app-owned reversible migrations, `Migration.render`/`install`/`apply`,
  optional PostgreSQL RLS guidance, and `Hanami::Diagnostics::MissingTables`.

### Modified Capabilities

None.

## Impact

- New gems at `gems/mankai-history` and `gems/mankai-history-sql` (zero changes required to
  existing Mankai gems; composes cleanly with `mankai-tenancy` and `mankai-audit` through public
  hooks and notifications).
- Monorepo wiring: root `Gemfile`, `examples/demo_app/Gemfile`, `Makefile` (`GEMS`),
  `tasks/Makefile.test` (`test/history`, `test/history-sql`, `test/all`, `test/sql-all`),
  `tasks/Makefile.lint`, `scripts/test-matrix`, `.reek.yml`, `.github/workflows/db-matrix.yml`,
  `tools/principles/checks/docs_and_repo_checks.rb`, `zensical.toml`, `AGENTS.md`, and two
  RubyGems trusted publishers.
- Documentation under `docs/guides/history/`, `docs/reference/history/index.md`,
  `docs/reference/history-sql/index.md`, and a minimal record-versioning example in
  `examples/demo_app`.
