# cache/cache-api Specification

## Purpose

Defines the methods of `Mankai::Cache` for reading, writing, fetching, deleting and counting
entries, and the options they accept.

## Requirements

### Requirement: Reading and writing
`read(key)` SHALL return the stored value or `nil` on a miss. `write(key, value)` SHALL store the
value and return `true`. `exist?(key)` SHALL report a usable entry without decoding its value.

#### Scenario: Writing then reading
- **WHEN** a caller writes `"hello"` under `"greeting"` and reads it
- **THEN** the read returns `"hello"`

### Requirement: Fetching
`fetch(key) { ... }` SHALL return the stored value on a hit. On a miss, it SHALL run the block with
the key, store the result, and return it. Without a block, it SHALL raise `ArgumentError`.

#### Scenario: A miss
- **WHEN** `fetch(["books", 1]) { load_book }` misses
- **THEN** the block runs once, and its result is stored and returned

### Requirement: Fetch options
`force: true` SHALL run the block even on a hit and store the result. `skip_nil: true` SHALL NOT
store a `nil` result.

#### Scenario: Skipping nil
- **WHEN** `fetch(key, skip_nil: true) { nil }` runs twice
- **THEN** the block runs both times

### Requirement: Multi-key methods
`read_multi` SHALL return a hash of the hits only. `write_multi` SHALL write every pair.
`fetch_multi` SHALL return values in the given key order, running the block once per missing key.
`delete_multi` SHALL return the number deleted.

#### Scenario: Fetching with one miss
- **WHEN** `"a"` and `"b"` are stored and `fetch_multi("a", "b", "c") { |k| k * 2 }` runs
- **THEN** it returns `{"a" => 1, "b" => 2, "c" => "cc"}`, and the block ran only for `"c"`

### Requirement: Expiry options
`expires_in:` SHALL set seconds until expiry, defaulting to the cache's `expires_in`, and
`expires_at:` SHALL set a `Time` and take precedence. An expired entry SHALL read as a miss.

#### Scenario: Both options
- **WHEN** a caller writes with `expires_in: 60` and `expires_at: now + 10`
- **THEN** the entry expires after 10 seconds

### Requirement: Counters
`increment(key, amount = 1)` and `decrement` SHALL atomically change an integer entry, starting
from 0, and return the new value. An existing entry SHALL keep its expiry, and a new one SHALL get
`expires_in`.

#### Scenario: A new counter
- **WHEN** `increment("signups")` runs on a missing key
- **THEN** it returns 1

### Requirement: Deleting, clearing and cleanup
`delete(key)` SHALL return whether there was an entry. `clear` SHALL delete every entry in the
store, including other namespaces'. `cleanup` SHALL delete expired entries from stores that keep
them, and return the number deleted.

#### Scenario: Deleting a missing key
- **WHEN** `delete("nope")` runs
- **THEN** it returns `false`

### Requirement: Stored key
`key_for(key)` SHALL return the string the cache stores a key under.

#### Scenario: A namespaced key
- **WHEN** `namespace` is `"app"` and a caller calls `key_for(["books", 1])`
- **THEN** it returns `"app:books/1"`

### Requirement: Undecodable data is a miss
When stored data can't be decoded, the read SHALL return a miss instead of raising.

#### Scenario: A removed class
- **WHEN** an entry holds a Marshal-encoded object whose class was removed in a deploy
- **THEN** reading it returns `nil`
