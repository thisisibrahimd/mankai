# Spec Delta

## Purpose

Provides RSpec and Minitest test helpers for asserting version history writes and framework-native store contract suites for backend authors.

## ADDED Requirements

### Requirement: Opt-in testing helpers and history_store
Requiring `mankai/history/testing` SHALL define `Mankai::History::Testing` (RSpec) and `Mankai::History::Testing::Assertions` (Minitest); `mankai/history` SHALL not load them automatically. Both modules SHALL define `history_store`, checking `defined?(::Hanami.app?) && ::Hanami.app?` before reading `Hanami.app["history.store"]` (else raising `ConfigurationError`), and SHALL raise `ConfigurationError` if the store lacks `recorded_versions`.

#### Scenario: Not loaded by default
- **WHEN** only `mankai/history` is required
- **THEN** `defined?(Mankai::History::Testing)` is nil

#### Scenario: Non-memory store rejected
- **WHEN** `history_store` returns a SQL store and a helper runs
- **THEN** `Mankai::History::ConfigurationError` is raised instructing the user to set `config.store = :memory`

### Requirement: RSpec matcher and Minitest assertions
`record_history_version(item_type = nil).with(**attrs)` SHALL match when at least one new version was appended during a single invocation of the block (including when negated), checking each attribute via `expected === version.to_h.fetch(key)`. `assert_history_version_recorded` and `refute_history_version_recorded` SHALL apply the same matching rules, return the block's value, and raise `ArgumentError` without a block. Unknown `Version` keys SHALL raise `ArgumentError`.

#### Scenario: Matching a recorded version
- **WHEN** `expect { op.call }.to record_history_version("Document").with(event: "update", version: 2)` runs and the block records version 2
- **THEN** the expectation passes

### Requirement: Dual RSpec and Minitest store contracts
Requiring `mankai/history/testing/store_examples` SHALL define RSpec shared examples `"a mankai-history store"`. Requiring `mankai/history/testing/store_contract` SHALL define Minitest module `Mankai::History::Testing::StoreContract` (zero RSpec dependency, host defines `#store`). Both SHALL verify full store semantics.

#### Scenario: Memory store passes both contracts
- **WHEN** the core suite runs `"a mankai-history store"` and exercises `Mankai::History::Testing::StoreContract` against `Stores::Memory.new`
- **THEN** every contract check passes
