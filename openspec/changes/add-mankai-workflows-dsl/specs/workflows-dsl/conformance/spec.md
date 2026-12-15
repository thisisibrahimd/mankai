# Spec Delta

## Purpose

Proves conformance with the DSL by running the specification's conformance test kit, and states
precisely which DSL versions and features are supported.

## ADDED Requirements

### Requirement: Conformance kit in CI
The gem's CI SHALL run the specification's conformance test kit (CTK) features for the pinned DSL
version, against the in-memory and SQL stores.

#### Scenario: Running the kit
- **WHEN** `make test/workflows-dsl` runs
- **THEN** every CTK scenario for implemented features runs, and the build fails on any failure

### Requirement: Declared coverage
The gem SHALL publish a coverage page listing:
- supported DSL versions
- every task type, call protocol and authentication scheme
- each one's status
- every documented deviation

#### Scenario: Reading coverage
- **WHEN** a user opens the coverage page
- **THEN** it lists the `$secrets` restriction and opt-in remote catalogs as deviations

### Requirement: Default task types
The runtime SHALL implement all 12 default task types: `call`, `do`, `emit`, `for`, `fork`,
`listen`, `raise`, `run`, `set`, `switch`, `try` and `wait`.

#### Scenario: A document using every task type
- **WHEN** the conformance fixture that uses all 12 task types runs
- **THEN** it completes with the expected output
