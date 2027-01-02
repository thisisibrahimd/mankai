# Spec Delta

## Purpose

Defines PostgreSQL Row-Level Security (RLS) transaction enforcement via Sequel-escaped
`set_config(..., true)`, per-instance Sequel transaction/query integration, mid-transaction
synchronization, and fail-closed database mode selection.

## ADDED Requirements

### Requirement: Transaction-local set_config and dual-GUC synchronization
`Mankai::Tenancy::SQL::Enforcer` SHALL bind tenant context on PostgreSQL via
`db.get(Sequel.function(:set_config, setting, value, true))` (zero `Sequel.lit`, default `setting`
`"app.tenant_id"` matching `/\A[a-z][a-z0-9_]*\.[a-z][a-z0-9_]*\z/`). Whenever `bypass_setting:` is
configured, every transition (`:tenant`, `:bypass`, `:none`) SHALL write both `setting` and
`bypass_setting` (`""` on `:tenant`/`:none`, `"on"` on `:bypass`).

#### Scenario: Transaction rollback or commit clears tenant GUC automatically
- **WHEN** a PostgreSQL transaction executes inside `with_tenant(acme)` and commits or rolls back
- **THEN** the next transaction checked out on the same connection outside `with_tenant` observes
  `current_setting('app.tenant_id', true)` as empty/NULL and sees zero RLS-protected rows

#### Scenario: Mid-transaction transition from without_tenant to with_tenant clears bypass_setting
- **WHEN** `bypass_setting: "app.rls_bypass"` is configured and one open transaction runs
  `runtime.without_tenant { ... }` followed by `runtime.with_tenant(acme) { ... }`
- **THEN** entering `with_tenant(acme)` sets `app.tenant_id = acme.id` AND clears
  `app.rls_bypass = ""`, so `acme` cannot read another tenant's rows

### Requirement: Per-instance Sequel extension and transaction hooks
When `install_extension: true` (default), `Enforcer` SHALL attach only to the configured
`Sequel::Database` via `db.extend(SequelExtension)` and detach cleanly on `stop` without
disconnecting the pool. `SequelExtension#transaction` SHALL pass `opts[:retry_on]` straight to
`super` (applying `set_config` once per attempt) and SHALL call `apply_current_context!` only when
`in_transaction?(server: opts[:server])` is true.

#### Scenario: Transaction retries and skip_transaction behave accurately
- **WHEN** `db.transaction(retry_on: ...)` retries inside `with_tenant(acme)` or
  `db.transaction(skip_transaction: true)` runs
- **THEN** each retry attempt runs `set_config` once, and `skip_transaction: true` does not issue
  an out-of-transaction `set_config`

### Requirement: Mid-transaction sync across servers and aborted-transaction safety
When `on_context_change` fires, `Enforcer` SHALL iterate `db.servers` and apply `set_config` on
every server where `db.in_transaction?(server: s)` is true, restoring the prior GUC in `ensure`.
When unwinding an exception, `Enforcer` SHALL skip or rescue `set_config` if the PG connection is
in aborted state (`PG::PQTRANS_INERROR` / `SQLSTATE 25P02`) so the original error is never masked.

#### Scenario: Mid-transaction tenant binding inside a transactional job
- **WHEN** `db.transaction` opens first and `runtime.with_tenant(acme)` is entered inside it
- **THEN** `on_context_change` immediately applies `set_config('app.tenant_id', acme.id, true)` on
  that active transaction and restores `""` in `ensure` before the transaction commits

#### Scenario: Database error inside with_tenant is never masked on unwind
- **WHEN** a query inside `db.transaction { runtime.with_tenant(acme) { ... } }` triggers a
  PostgreSQL constraint violation putting the transaction into aborted state (`25P02`)
- **THEN** the original `Sequel::ConstraintViolation` propagates unchanged instead of being
  replaced by `PG::InFailedSqlTransaction` during `ensure`

### Requirement: Configurable outside_transaction policy and registry bypass
For PostgreSQL queries under an active enforced context outside `db.transaction`, `Enforcer` SHALL
enforce `outside_transaction:` (`:wrap` default wraps in `db.transaction`; `:raise` raises
`Mankai::Tenancy::SQL::TransactionRequiredError`). Queries under `mode == :none` SHALL NOT wrap.
Internal `SQL::Store` and `Verifier` queries SHALL run inside
`SequelExtension.without_transaction_guard` so shared-DB lookups never fail under `:raise`.

#### Scenario: Auto-commit read works under :wrap and fails closed under :raise
- **WHEN** `db[:projects].all` runs inside `with_tenant(acme)` outside `db.transaction`
- **THEN** `:wrap` wraps it in a transaction with `set_config` returning only `acme`'s rows, while
  `:raise` raises `TransactionRequiredError` (yet `sql_store.find(other_id)` still succeeds)

### Requirement: Explicit database mode for non-PostgreSQL databases
`Enforcer.new(db:, runtime:, ...)` (and `SQL.enforcer(gateway:, ...)` when given a concrete
`Sequel::Database` or invoked by `ProviderSource`) SHALL default to `rls: :require`, raising
`Mankai::Tenancy::SQL::UnsupportedDatabaseError` on SQLite, MySQL, or MariaDB. Configuring
`rls: :application_only` SHALL explicitly opt in to non-RLS databases and emit zero PostgreSQL
`set_config` calls.

#### Scenario: SQLite requires explicit :application_only opt-in
- **WHEN** `Enforcer.new(db: sqlite_db, runtime: runtime)` (or `SQL.enforcer(gateway: sqlite_db)`)
  runs with default `rls: :require`
- **THEN** it raises `Mankai::Tenancy::SQL::UnsupportedDatabaseError`
- **AND** with `rls: :application_only`, it attaches cleanly on SQLite, MySQL, and MariaDB
