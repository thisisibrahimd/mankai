# workflows/search Specification

## Purpose

Attaches memo data and declared search attributes to runs, so operators and apps can find and
filter runs by business values.

## Requirements

### Requirement: Memo
A run SHALL accept a size-capped JSON memo at start (encoded through the configured payload codec),
readable through `describe` as an immutable value, and not indexed.

#### Scenario: Describing a run with a memo
- **WHEN** a run starts with memo `{"customer" => "acme"}`
- **THEN** `describe` returns that memo

### Requirement: Declared search attributes
Search attributes SHALL be declared in the provider at boot with a type (`:string`, `:integer`,
`:time`, or `:boolean`), raising `Mankai::Workflows::ConfigurationError` on invalid declarations.
A run SHALL be able to set or update them as recorded commands (size-capped strings in plaintext
index columns, with `:time` values normalized to UTC `.getutc`).

#### Scenario: Updating an attribute during a run
- **WHEN** a workflow calls `upsert_search_attributes(order_total: 120)`
- **THEN** `list(where: {order_total: 100..})` includes the run

### Requirement: Search attribute filtering safety
`list(where:)` SHALL validate filter keys against declared attributes, check key presence
(`hash.key?`) so `false` and `nil` values match accurately, normalize `:time` bounds to UTC, and
build SQL via Sequel's DSL only (zero `Sequel.lit`).

#### Scenario: An undeclared attribute
- **WHEN** a workflow sets an attribute that isn't declared, or `list(where:)` filters by an
  undeclared key
- **THEN** the workflow faults with error type `configuration` (or `list` returns
  `Failure[:invalid_filter, key]`)
