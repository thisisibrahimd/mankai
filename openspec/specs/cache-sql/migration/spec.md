# cache-sql/migration Specification

## Purpose

Defines how the cache entries table is added to an app or a plain database through the migration
API.

## Requirements

### Requirement: Installing the migration
`Migration.install(root:, table:, gateway:)` SHALL write
`<timestamp>_create_mankai_cache_entries.rb` into `config/db/migrate`, or
`config/db/<gateway>_migrate` for another gateway, unless the app has it, and return its path.

#### Scenario: Installing twice
- **WHEN** `install` runs after the migration exists
- **THEN** it prints `Migration already exists` and writes nothing

### Requirement: Idempotent migration
The migration SHALL leave an existing table alone, and SHALL use the given `table:` name.

#### Scenario: A custom table
- **WHEN** both `install` and the store get `table: :my_cache`
- **THEN** entries are stored in `my_cache`

### Requirement: Rendering and applying
`Migration.render(table:)` SHALL return the migration source, and `Migration.apply(db, direction,
table:)` SHALL apply it to a `Sequel::Database` directly, with `:down` dropping the table.

#### Scenario: Testing outside Hanami
- **WHEN** a test calls `Migration.apply(Sequel.sqlite)`
- **THEN** the table exists, and a store on that database works
