# cache/testing Specification

## Purpose

Supports testing code that uses the cache, and testing custom stores, with a controllable clock and
shared store examples.

## Requirements

### Requirement: Controllable clock
The cache SHALL compute expiry from its `clock`, so tests can move time without sleeping.

#### Scenario: Expiring without sleep
- **WHEN** a test writes with `expires_in: 60` and moves its clock 61 seconds ahead
- **THEN** the read returns `nil`

### Requirement: Shared store examples
`mankai/cache/testing/store_examples` SHALL define the shared examples `"a mankai-cache store"`,
which check a store against the store interface. `cleanup: false` SHALL skip expiry-based cleanup
checks.

#### Scenario: Checking a custom store
- **WHEN** a spec runs `it_behaves_like "a mankai-cache store"` for its store
- **THEN** the store is checked against every interface method
