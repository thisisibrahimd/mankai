# Spec Delta

## Purpose

Registers `mankai-history` in dry-system / Hanami 3 containers with a lazy, retry-safe provider lifecycle and provides `hanami history` CLI commands when the Hanami CLI is loaded.

## ADDED Requirements

### Requirement: Provider source registration and components
Requiring `mankai/history` SHALL register dry-system provider source `:history` in group `:mankai_history`. With `namespace: true`, starting the provider SHALL register `<name>.recorder`, `<name>.store`, and `<name>.context`. `config.store` SHALL be required (`nil` raises `store is required`; `false` or other invalid values raise `store must be`; accepts `:memory`, store object, or factory) and slices SHALL support independent providers.

#### Scenario: Booting provider with memory store
- **WHEN** a container registers `:history` from `:mankai_history` with `config.store = :memory`
- **THEN** `"history.recorder"`, `"history.store"`, and `"history.context"` are registered

#### Scenario: Missing or false store raises ConfigurationError
- **WHEN** the provider starts with `config.store = nil` or `config.store = false`
- **THEN** `Mankai::History::ConfigurationError` is raised with message starting `store is required` or `store must be` respectively

### Requirement: Provider lifecycle prepare, retry-safe start, and stop
`prepare` and `start` SHALL validate `notifications_key` (nil or non-empty non-dot-only String/Symbol, else `ConfigurationError`). `prepare` SHALL register `mankai.history.{record,prune}` on the bus when available (never caching `NULL`). `start` SHALL spawn zero threads/pools and close any owned store on failure so retries succeed cleanly. `stop` SHALL close only owned stores responding to `close` and reset state in `ensure`.

#### Scenario: Retry after failed start
- **WHEN** `start` fails after building an owned store that responds to `close`
- **THEN** the owned store is closed before the error propagates and a subsequent `start` succeeds

### Requirement: Hanami CLI commands and installer registry
When `Hanami::CLI::Commands::App::Command` is defined, `mankai/history` SHALL register `history install` and `history prune` with thread-safe `Mankai::History::CLI.installers` (`private_constant :INSTALLERS`). `history prune` SHALL parse `--before` via `Time.iso8601` and `--keep-last` via `Integer(val, 10)`. Commands SHALL write errors to `error_output`, rescue `Mankai::History::Error`, `ArgumentError`, `Dry::Core::Container::KeyError`, and `Sequel::DatabaseError` (when defined), and exit 1.

#### Scenario: Unknown install backend
- **WHEN** `hanami history install --backend=redis` runs
- **THEN** it prints `Backend redis has no installer (installers: <names or none>)` to `error_output` and exits with status 1

#### Scenario: CLI prune command
- **WHEN** `hanami history prune --keep-last=10` runs against a configured provider
- **THEN** it prints `deleted=<n> items=<n>` to `output` and exits with status 0
