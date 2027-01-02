# Proposal

## Why

Hanami 3 apps have no audit log. Existing Ruby audit libraries rely on ORM model callbacks that
do not apply to ROM and Sequel. They also record data versions rather than audit events: they
miss actions that change no row (logins, exports, permission checks), lose their records when
the audited row is deleted, and give no evidence that the log wasn't edited. Apps that need an
audit trail for compliance or incident response build one by hand each time. Mankai should offer
one, built the way its other gems are.

## What Changes

- New core gem `mankai-audit` (`Mankai::Audit`), version 0.1.0, with no Hanami dependency:
  - An immutable `Event` value with 17 fields, ids from mankai-id (`aud_` plus a lowercase ULID),
    normalization of values to JSON types, and redaction of secret keys.
  - A `Recorder` component that application code calls explicitly, usually inside the same
    transaction as the business change. Nothing is recorded by callbacks or naming conventions.
  - A `ContextScope` component and Rack `Middleware` that carry the actor, tenant and request
    details of the current request or job, without globals or Hanami core coupling.
  - A per-tenant SHA-256 hash chain that makes edited, deleted, inserted or reordered events
    detectable, and a verification operation.
  - Querying with filters and keyset pagination that returns Results, and per-target history.
  - Retention: purging events older than a configured period, leaving checkpoints so the chain
    still verifies.
  - A store interface, a thread-safe memory store, and dual RSpec (`store_examples.rb`) and
    Minitest (`store_contract.rb`) contract suites for store authors.
  - Events on the app's `notifications` bus registered during `prepare`: `mankai.audit.record`,
    `mankai.audit.verify`, `mankai.audit.purge`.
  - A dry-system provider source (`:audit` in group `:mankai_audit`, with `prepare`, `start`,
    and `stop`) and `hanami audit` CLI commands: `install`, `verify`, `purge`, `heads`.
  - Test helpers for RSpec and Minitest.
- New adapter gem `mankai-audit-sql` (`Mankai::Audit::SQL`), version 0.1.0:
  - A SQL store on Sequel for PostgreSQL, MySQL 8+, MariaDB and SQLite, sharing the app's
    connection so audit writes join the app's transactions.
  - A pure-Ruby + ERB migration creating three tables and append-only database triggers,
    installed with `hanami audit install --backend=sql`, plus `Hanami::Diagnostics::MissingTables`.
- Out of scope for 0.1.0: delivery to external audit services (HTTP, queues, outbox), automatic
  capture of database changes (callbacks, triggers on app tables, CDC), external anchoring of
  chain hashes, SQL queries inside `metadata`, and a web UI.

## Capabilities

### New Capabilities

- `audit/event-model`: the event's fields, ids, validation, value normalization and redaction.
- `audit/recording`: recording events through the recorder, and the gem's error classes.
- `audit/context`: the context scope, its value, and the Rack middleware that fills it.
- `audit/store-interface`: the store contract, chains and sequences, and the memory store.
- `audit/integrity`: canonical JSON, event hashes, chain heads and chain verification.
- `audit/querying`: filters, ordering, keyset pagination and per-target history.
- `audit/retention`: the retention setting, purge guards and checkpoints.
- `audit/notifications`: events published on the notifications bus.
- `audit/provider`: the provider source and its settings.
- `audit/cli`: the `hanami audit` commands.
- `audit/testing`: test helpers for apps and RSpec/Minitest contract suites for store authors.
- `audit-sql/store`: the SQL store's behavior on each supported database.
- `audit-sql/migration`: the tables, indexes, triggers, diagnostics and installer.

### Modified Capabilities

None.

## Impact

- New gems at `gems/mankai-audit` and `gems/mankai-audit-sql`, each with its own version,
  changie state, pinned `.rubocop.yml`, `spec/integration/loading_spec.rb`, `.reek.yml` spec
  exclusions, `tools/principles/checks/docs_and_repo_checks.rb` registrations, make targets
  (`test/audit`, `test/audit-sql`, `test/sql-all` preserving `test/hardening-sql`), CI,
  database-matrix and release entries.
- Depends on `mankai-id` at runtime (`~> 0.1.0`, alongside `mankai-jobs` and `mankai-workflows`).
- Docs: reference pages, task guides, an explanation page, and rows in the compatibility table.
- Apps gain three tables (default prefix `audit_`) plus triggers, created by an app-owned
  migration, plus `Hanami::Diagnostics::MissingTables` integration.
- Audited writes in one tenant serialize on that tenant's chain-head row until the surrounding
  transaction commits (see design.md, Risks / Trade-offs).
- One-time release setup: two more trusted publishers on rubygems.org.

