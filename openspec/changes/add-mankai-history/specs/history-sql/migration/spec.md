# Spec Delta

## Purpose

Defines app-owned reversible migrations for `mankai-history-sql`, strict identifier validation, pure-Ruby `apply`, optional PostgreSQL RLS compatibility, and `Hanami::Diagnostics::MissingTables`.

## ADDED Requirements

### Requirement: Migration rendering and pure-Ruby apply
`Mankai::History::SQL::Migration.render(table_prefix: "history_", migration_dsl: "ROM::SQL")` SHALL validate `table_prefix` (`/\A[a-z][a-z0-9_]{0,29}\z/` with encoding guard) and `migration_dsl` (`"ROM::SQL"` or `"Sequel"`, else `ConfigurationError`), returning RuboCop-clean Ruby source (`# frozen_string_literal: true`) for `<prefix>item_heads` and `<prefix>versions`. `Migration.apply(db, direction = :up, table_prefix: "history_")` SHALL run pure-Ruby Sequel DDL with zero `eval`.

#### Scenario: Idempotent up and reversible down
- **WHEN** `Migration.apply(db, :up)` runs twice and then `Migration.apply(db, :down)` runs twice
- **THEN** all calls succeed, `:up` creates both tables and indexes, and `:down` drops them cleanly

#### Scenario: Invalid migration_dsl rejected
- **WHEN** `Migration.render(migration_dsl: "system('id')")` is called
- **THEN** `Mankai::History::ConfigurationError` is raised

### Requirement: Installer and CLI hook
`Migration.install(root:, out:, table_prefix: "history_", gateway: nil, now: Time.now.utc)` SHALL validate `table_prefix` and non-nil `gateway` (`/\A[a-z_][a-z0-9_]*\z/`, else `ConfigurationError`), write `config/db/migrate/<timestamp>_create_mankai_history_tables.rb` (or `config/db/<gateway>_migrate/`), and return the path without overwriting an existing migration. Requiring `mankai/history/sql` when `Mankai::History::CLI` is defined SHALL register the `:sql` installer.

#### Scenario: Fresh and repeat install
- **WHEN** `Migration.install` runs twice in the same app directory
- **THEN** the first creates the migration file and the second prints `Migration already exists: <path>` without writing

#### Scenario: Path traversal gateway rejected
- **WHEN** `Migration.install(root:, out:, gateway: "../escape")` is called
- **THEN** `Mankai::History::ConfigurationError` is raised and nothing is written

### Requirement: Missing tables diagnostics
`mankai-history-sql` SHALL provide `Mankai::History::SQL::Diagnostics::MissingTables` (traversing `exception.cause` with a cycle guard and anchoring table matches on `\w*history_(?:versions|item_heads)\b|\w*item_heads\b` to avoid false positives on unrelated `*versions` tables) and `hanami_diagnostics.rb` registering BOTH `"Sequel::DatabaseError"` and `"Mankai::History::StoreError"`, suggesting `bundle exec hanami history install` and `bundle exec hanami db migrate`.

#### Scenario: Missing table error matched on raw Sequel or wrapped StoreError
- **WHEN** a raw `Sequel::DatabaseError` or a `Mankai::History::StoreError` caused by it reports that `history_versions` does not exist
- **THEN** `Diagnostics::MissingTables` applies and suggests `hanami history install` and `hanami db migrate`
- **AND WHEN** a `Sequel::DatabaseError` reports that `schema_versions` does not exist
- **THEN** `Diagnostics::MissingTables` does not apply

### Requirement: Optional PostgreSQL RLS compatibility
`mankai-history-sql`'s README SHALL document how multi-tenant PostgreSQL apps using `mankai-tenancy-sql` can enable Row-Level Security on `<prefix>versions` and `<prefix>item_heads` using `tenant_column: :scope_key`.

#### Scenario: README documents RLS setup
- **WHEN** a reader opens the `mankai-history-sql` README multi-tenancy section
- **THEN** it shows enabling RLS on `history_versions` and `history_item_heads` with `scope_key`
