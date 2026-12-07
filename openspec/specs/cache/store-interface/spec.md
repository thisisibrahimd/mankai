# cache/store-interface Specification

## Purpose

Defines the contract for custom cache stores, which keep encoded entries under string keys while
the cache handles keys, expiry, versions and encoding.

## Requirements

### Requirement: Required methods
A store SHALL include `Mankai::Cache::Store` and implement `read(key)`,
`write(key, data, expires_at:)` (seconds since the epoch or `nil`), `delete(key)`, `update(key)`,
`clear` and `cleanup(now)`.

#### Scenario: A custom store
- **WHEN** an app configures a store implementing those methods
- **THEN** every cache method works through it

### Requirement: Atomic update
`update(key) { |data| ... }` SHALL atomically yield the current data or `nil`, and write the
`[data, expires_at]` the block returns.

#### Scenario: Concurrent increments
- **WHEN** two threads increment through `update` at once
- **THEN** both increments are counted

### Requirement: Expiry is checked by the cache
A store MAY use `expires_at` to evict entries, but the cache SHALL check expiry on every read.

#### Scenario: A store that ignores expires_at
- **WHEN** a store returns data past its `expires_at`
- **THEN** the cache treats it as a miss

### Requirement: Default batch methods
`Mankai::Cache::Store` SHALL provide `read_multi`, `write_multi` and `delete_multi` that handle one
key at a time, and a `close` that does nothing.

#### Scenario: A store without read_multi
- **WHEN** a store implements only the required methods and `read_multi` is called
- **THEN** it reads each key in turn
