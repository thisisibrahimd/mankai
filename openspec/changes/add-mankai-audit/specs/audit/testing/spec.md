# Spec Delta

## Purpose

Gives apps that test with RSpec or Minitest a simple way to assert that code recorded, or did not record, an audit event, and gives store authors shared examples that check a store against the contract.

## ADDED Requirements

### Requirement: Test helpers load on request
Requiring `mankai/audit/testing` SHALL define `Mankai::Audit::Testing` (RSpec matchers) and `Mankai::Audit::Testing::Assertions` (Minitest assertions). The core gem SHALL not load them otherwise.

#### Scenario: Not loaded by default
- **WHEN** only `mankai/audit` is required
- **THEN** `defined?(Mankai::Audit::Testing)` is nil

### Requirement: Helpers read the memory store
Both `Mankai::Audit::Testing` and `Mankai::Audit::Testing::Assertions` SHALL define `audit_store`, defaulting to `Hanami.app["audit.store"]` when Hanami is loaded (else raising `ConfigurationError`) and overridable per test class. When the store does not respond to `events`, helpers SHALL raise `ConfigurationError` with message `audit test helpers need the memory store; set config.store = :memory in tests`.

#### Scenario: SQL store in tests
- **WHEN** the app's test environment uses the SQL store and a helper runs
- **THEN** `Mankai::Audit::ConfigurationError` is raised with that message

### Requirement: RSpec block matcher
`record_audit_event(action)` SHALL accept a String or Symbol action and return a block matcher that passes when at least one event with that action was appended to `audit_store` while the block ran (invoking the block once even when negated). `.with(**attrs)` SHALL further require, for each key, that `expected === event.to_h.fetch(key)`.

#### Scenario: Event recorded
- **WHEN** `expect { update_user.call(id: 7, attrs: {name: "Janet"}) }.to record_audit_event("user.updated").with(target_id: "7")` runs and the operation records that event
- **THEN** the expectation passes

#### Scenario: Event not recorded
- **WHEN** the block records nothing
- **THEN** the expectation fails with message `expected block to record audit event "user.updated" with {target_id: "7"}, but recorded: [none]`

#### Scenario: Negated
- **WHEN** `expect { find_user.call(id: 7) }.not_to record_audit_event("user.updated")` runs and nothing is recorded
- **THEN** the expectation passes

### Requirement: Minitest assertions
`assert_audit_event_recorded(action, **attrs) { ... }` and `refute_audit_event_recorded(action, **attrs) { ... }` SHALL apply the same matching rules and failure messages as the RSpec matcher and return the block's value. Without a block they SHALL raise `ArgumentError`.

#### Scenario: Assertion passes
- **WHEN** `assert_audit_event_recorded("user.updated", target_id: "7") { update_user.call(id: 7, attrs: {name: "Janet"}) }` runs and the event is recorded
- **THEN** the assertion passes and returns the operation's result

#### Scenario: Assertion fails
- **WHEN** the block records only `user.viewed`
- **THEN** the assertion fails with message `expected block to record audit event "user.updated" with {target_id: "7"}, but recorded: [user.viewed]`

### Requirement: Shared store examples and Minitest contract
Requiring `mankai/audit/testing/store_examples` SHALL define RSpec shared examples `"a mankai-audit store"`. Requiring `mankai/audit/testing/store_contract` SHALL define the Minitest module `Mankai::Audit::Testing::StoreContract` (zero RSpec dependency, host defines `#store`). Both SHALL cover the store contract groups listed in design.md, "Test helpers".

#### Scenario: Memory store passes
- **WHEN** the core suite runs `it_behaves_like "a mankai-audit store"` and exercises `Mankai::Audit::Testing::StoreContract` with `Mankai::Audit::Stores::Memory.new`
- **THEN** every shared store check passes

