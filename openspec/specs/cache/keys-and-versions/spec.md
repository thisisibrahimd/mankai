# cache/keys-and-versions Specification

## Purpose

Defines how cache keys are built from Ruby values, shortened when long, and how versions invalidate
entries without changing their keys.

## Requirements

### Requirement: Accepted key parts
A key SHALL be a `String`, `Symbol`, number, boolean, `nil`, `Time`, `Date`, an object with
`cache_key`, or an `Array` or `Hash` of these. Any other key SHALL raise
`Mankai::Cache::InvalidKeyError`.

#### Scenario: An object without cache_key
- **WHEN** a caller reads with `Object.new` as the key
- **THEN** the cache raises `InvalidKeyError`

### Requirement: Key expansion
Array parts SHALL be joined with `/`. Hash pairs SHALL be sorted by name and joined as `name=value`.
A `Time` SHALL be converted to UTC.

#### Scenario: Array and hash keys
- **WHEN** keys `["books", 1, :en]` and `{page: 2, locale: :en}` are used
- **THEN** they are stored as `"books/1/en"` and `"locale=en/page=2"`

### Requirement: Long keys
Keys longer than `max_key_size` bytes SHALL be shortened and given a SHA-256 digest suffix, so
distinct long keys stay distinct.

#### Scenario: A 400-byte key
- **WHEN** `max_key_size` is 250 and the key is 400 bytes
- **THEN** the stored key is at most 250 bytes and ends in a digest

### Requirement: Versions
An entry written with a version SHALL be a miss when read with another version or none. Versions
SHALL be compared as strings.

#### Scenario: A newer version
- **WHEN** an entry is written with `version: 3` and read with `version: 4`
- **THEN** the read returns `nil`

#### Scenario: Integer and string versions
- **WHEN** an entry is written with `version: 3` and read with `version: "3"`
- **THEN** the read hits

### Requirement: Versions from objects
An object with `cache_version` SHALL supply its key's version. Versions of several parts SHALL be
joined with `/`, and a `version:` option SHALL override them.

#### Scenario: An updated record
- **WHEN** a book's `cache_version` changes after an update
- **THEN** `fetch(book) { ... }` recomputes and replaces the same entry
