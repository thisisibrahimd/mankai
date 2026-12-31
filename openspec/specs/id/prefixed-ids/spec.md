# id/prefixed-ids Specification

## Purpose

Defines id types that put a lowercase prefix and a chosen delimiter before a lowercase ULID, so
an id shows what it identifies, as in `run_01jf8x6r3k9q2m5v7w4y0z1a2b`.

## Requirements

### Requirement: Id types are declared explicitly
An app SHALL declare each id type with a prefix and a delimiter. The delimiter SHALL default to
`_` when it isn't given.

#### Scenario: Declaring an id type
- **WHEN** an app declares an id type with prefix `run`
- **THEN** the type's delimiter is `_`
- **AND** ids of that type look like `run_01jf8x6r3k9q2m5v7w4y0z1a2b`

### Requirement: Prefixes are lowercase letters
A prefix SHALL be 1 to 63 lowercase ASCII letters (`a` to `z`). Declaring a type with any other
prefix SHALL raise a configuration error that says which rule failed.

#### Scenario: A valid prefix
- **WHEN** an app declares an id type with prefix `run`
- **THEN** the declaration succeeds

#### Scenario: An invalid prefix
- **WHEN** an app declares an id type with prefix `Run`, `run2`, `run_job`, an empty string, or 64
  letters
- **THEN** the declaration raises a configuration error naming the rule

### Requirement: Any delimiter
A delimiter SHALL be any string of 0 to 8 characters that contains no whitespace or control
characters, including letters, digits, punctuation and the empty string.

#### Scenario: Common delimiters
- **WHEN** an app declares types with prefix `run` and delimiters `_`, `-`, `:`, `.`, `/`, `--`
  and `::`
- **THEN** each type generates ids such as `run_01jf…`, `run-01jf…`, `run:01jf…`, `run.01jf…`,
  `run/01jf…`, `run--01jf…` and `run::01jf…`

#### Scenario: No delimiter
- **WHEN** an app declares a type with prefix `run` and an empty delimiter
- **THEN** ids look like `run01jf8x6r3k9q2m5v7w4y0z1a2b`

#### Scenario: An invalid delimiter
- **WHEN** an app declares a type whose delimiter contains a space, a tab, a newline, or more than
  8 characters
- **THEN** the declaration raises a configuration error naming the rule

### Requirement: Generating prefixed ids
An id type SHALL generate ids made of its prefix, then its delimiter, then a new lowercase ULID,
and SHALL support the same deterministic generation as ULIDs.

#### Scenario: Generating an id
- **WHEN** an app generates an id from the type with prefix `job` and delimiter `_`
- **THEN** the id is `job_` followed by a 26-character lowercase ULID

#### Scenario: Deterministic generation
- **WHEN** an id type generates two ids from the same time and identically seeded random sources
- **THEN** both ids are equal

### Requirement: Parsing is unambiguous for every delimiter
An id type SHALL parse an id by taking its last 26 characters as the ULID and requiring the rest to
be exactly the type's prefix followed by its delimiter. This works for every delimiter, including
letters and the empty string.

#### Scenario: Parsing a valid id
- **WHEN** the type with prefix `run` and delimiter `_` parses `run_01jf8x6r3k9q2m5v7w4y0z1a2b`
- **THEN** the result is `Success` with an id value whose prefix is `run`, whose delimiter is `_`,
  and whose ULID is `01jf8x6r3k9q2m5v7w4y0z1a2b`

#### Scenario: Parsing with a letter delimiter
- **WHEN** the type with prefix `run` and delimiter `x` parses `runx01jf8x6r3k9q2m5v7w4y0z1a2b`
- **THEN** the result is `Success` with ULID `01jf8x6r3k9q2m5v7w4y0z1a2b`

#### Scenario: Parsing an id of another type
- **WHEN** the type with prefix `run` parses `job_01jf8x6r3k9q2m5v7w4y0z1a2b`
- **THEN** the result is `Failure(:wrong_prefix)`

#### Scenario: Parsing an id with the wrong delimiter
- **WHEN** the type with prefix `run` and delimiter `_` parses `run-01jf8x6r3k9q2m5v7w4y0z1a2b`
- **THEN** the result is `Failure(:wrong_delimiter)`

#### Scenario: Parsing an id with an invalid ULID part
- **WHEN** the type with prefix `run` parses `run_01JF8X6R3K9Q2M5V7W4Y0Z1A2B`
- **THEN** the result is the ULID parsing failure, `Failure(:not_lowercase)`

### Requirement: Parsing an id of unknown type
The library SHALL parse an id against a given delimiter alone, returning its prefix and ULID, for
callers that accept several types. The prefix SHALL follow the same rule as a declared type's
prefix, and an invalid delimiter SHALL raise a configuration error.

#### Scenario: Reading the prefix of an unknown id
- **WHEN** an app parses `evt-01jf8x6r3k9q2m5v7w4y0z1a2b` with delimiter `-` and no prefix
- **THEN** the result is `Success` with prefix `evt` and the ULID

#### Scenario: An unknown id with an invalid prefix
- **WHEN** an app parses `EVT-01jf8x6r3k9q2m5v7w4y0z1a2b` with delimiter `-`
- **THEN** the result is `Failure(:invalid_prefix)`

#### Scenario: Parsing with an invalid delimiter
- **WHEN** an app parses an id with a delimiter that contains a space
- **THEN** a configuration error is raised that names the whitespace rule

### Requirement: Ordering and time of prefixed ids
Ids of one type SHALL sort in the same order as their ULIDs, and an id type SHALL return the
creation time of any valid id of that type.

#### Scenario: Sorting ids of one type
- **WHEN** two ids of type `run` are generated one millisecond apart
- **THEN** the earlier id sorts first in a byte-wise string comparison

### Requirement: Maximum length
An id type SHALL report the maximum length of its ids, which is the prefix length plus the
delimiter length plus 26, so storage columns can be sized from it.

#### Scenario: Sizing a column
- **WHEN** an app asks the type with prefix `run` and delimiter `_` for its length
- **THEN** the answer is 30
