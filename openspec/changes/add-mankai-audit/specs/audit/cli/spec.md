# Spec Delta

## Purpose

Gives operators `hanami audit` commands to install a backend's migration, verify the log, purge old events and export chain heads, loaded only when the Hanami CLI is present.

## ADDED Requirements

### Requirement: Commands are registered with the Hanami CLI
When `mankai/audit` is required after `Hanami::CLI::Commands::App::Command` is defined (the gem is in the Gemfile's `:cli` group), the gem SHALL register `audit install`, `audit verify`, `audit purge` and `audit heads`. Otherwise it SHALL not load any CLI code.

#### Scenario: Commands available
- **WHEN** an app has `gem "mankai-audit", group: [:default, :cli]` and runs `bundle exec hanami audit --help`
- **THEN** the four commands are listed

### Requirement: Install command
`hanami audit install [--backend=sql] [--table-prefix=PREFIX] [--gateway=NAME]` SHALL look up the backend in the thread-safe `Mankai::Audit::CLI.installers` registry and call it with the app root, output stream, and options. When no installer is registered, it SHALL print `Backend <name> has no installer (installers: <names>)` to `error_output` (`err`/`stderr`/`$stderr`) and exit with status 1.

#### Scenario: SQL backend installed
- **WHEN** mankai-audit-sql is loaded and `hanami audit install` runs
- **THEN** the SQL migration is written and its path is printed

#### Scenario: Unknown backend
- **WHEN** `hanami audit install --backend=redis` runs
- **THEN** it prints `Backend redis has no installer (installers: sql)` and exits with status 1

### Requirement: Verify command
`hanami audit verify [--provider=audit] [--chain=KEY]` SHALL prepare the app, start the provider, run `verify`, print one line per failure as `<chain_key> <sequence> <kind>` (kind without a colon), then `chains=<n> events=<n> failures=<n>`, and exit 0 when there are no failures and 1 otherwise.

#### Scenario: Tampered log
- **WHEN** one event's row was altered
- **THEN** the command prints that event's failure line and the summary, and exits with status 1

### Requirement: Purge command
`hanami audit purge [--provider=audit] [--before=ISO8601]` SHALL purge through the recorder, with `before` defaulting to now minus `retention_period`, print `deleted=<n> checkpoints=<n>`, and exit 0. On `ConfigurationError` or `RetentionError`, or an unparsable `--before`, it SHALL print the error message and exit with status 1.

#### Scenario: Retention not set
- **WHEN** the command runs and `retention_period` is nil
- **THEN** it prints `retention_period is not set` and exits with status 1

#### Scenario: Invalid before
- **WHEN** `--before=yesterday` is given
- **THEN** it prints `--before must be an ISO 8601 time, such as 2026-01-01T00:00:00Z` and exits with status 1

### Requirement: Heads command
`hanami audit heads [--provider=audit]` SHALL print the chain heads as one JSON Array of objects with keys `chain_key`, `sequence` and `event_hash`, in that key order, sorted by `chain_key`, and exit 0.

#### Scenario: Exporting heads
- **WHEN** chain `"acme"` has 3 events and no other chain exists
- **THEN** the output is `[{"chain_key":"acme","sequence":3,"event_hash":"<hash>"}]` followed by a newline

