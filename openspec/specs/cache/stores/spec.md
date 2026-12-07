# cache/stores Specification

## Purpose

Defines the built-in memory, file and null stores, and what each guarantees about sharing,
persistence, eviction and atomic counters.

## Requirements

### Requirement: Memory store
`Stores::Memory` SHALL keep encoded entries in the process. Past `size` bytes, it SHALL evict the
least recently used entries until it is at three-quarters of `size`.

#### Scenario: Mutating a read value
- **WHEN** a caller reads a cached array and appends to it
- **THEN** the next read returns the original array

#### Scenario: Over size
- **WHEN** writes push the store past `size`
- **THEN** least recently used entries are evicted down to 75% of `size`

### Requirement: File store
`Stores::File` SHALL keep one file per entry, named by the key's SHA-256 digest in two levels of
subdirectories, write through a temporary file renamed into place, and lock a file for `increment`.
Outside Hanami, `path:` SHALL be required.

#### Scenario: Counting across processes
- **WHEN** two processes on one machine increment the same key
- **THEN** both increments are counted

### Requirement: File store cleanup
The file store SHALL delete an entry only when it is overwritten or deleted, or when `cleanup`
runs. `cleanup` SHALL also delete temporary and lock files left by a crash.

#### Scenario: Expired entries on disk
- **WHEN** entries expire and `cleanup` isn't called
- **THEN** their files remain, and reads miss them

### Requirement: Null store
`Stores::Null` SHALL keep nothing: every read SHALL miss, `fetch` SHALL always run its block, and
`increment` SHALL return `amount`.

#### Scenario: Turning caching off
- **WHEN** the store is `:null` and `fetch` runs twice
- **THEN** the block runs twice
