# cache/serialization Specification

## Purpose

Defines how cached values become bytes: the built-in Marshal and JSON serializers, custom
serializers, and compression.

## Requirements

### Requirement: Marshal serializer
The default `:marshal` serializer SHALL round-trip strings, numbers, symbols, times, arrays, hashes
and instances of named classes. Values it can't dump, such as ROM structs, SHALL raise
`Mankai::Cache::SerializationError` with the original error as `cause`.

#### Scenario: Caching a ROM struct
- **WHEN** a caller writes a ROM struct with `:marshal`
- **THEN** the write raises `SerializationError`

### Requirement: JSON serializer
The `:json` serializer SHALL store plain data. Hash keys, symbols and times SHALL come back as
strings, and other objects SHALL be stored as their `to_s`.

#### Scenario: Symbol keys
- **WHEN** a caller writes `{title: "Dune"}` with `:json` and reads it
- **THEN** the read returns `{"title" => "Dune"}`

### Requirement: Custom serializers
`serializer` SHALL accept any object with `dump(value)` returning a `String` and `load(string)`. A
`TypeError` from `dump` SHALL become `SerializationError`. Any other value SHALL raise
`ConfigurationError`.

#### Scenario: Rejecting a value
- **WHEN** a custom serializer raises `TypeError` for a value
- **THEN** the write raises `SerializationError`

### Requirement: Compression
With `compress` true, values of at least `compress_threshold` bytes SHALL be compressed with
Deflate when that makes them smaller.

#### Scenario: A small value
- **WHEN** a 100-byte value is written with the default threshold
- **THEN** it is stored uncompressed
