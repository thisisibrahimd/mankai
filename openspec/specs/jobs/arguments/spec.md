# jobs/arguments Specification

## Purpose

Keeps job arguments safe to store and replay: plain JSON by default, optional dry-schema contracts
checked on enqueue and before running, and opt-in serializers for other types.

## Requirements

### Requirement: JSON-safe arguments only
By default, the enqueuer SHALL accept only strings, integers, finite floats, booleans, `nil`,
arrays and hashes with string or symbol keys, and SHALL fail with `:unserializable_args` for any
other value.

#### Scenario: Passing a record
- **WHEN** a caller enqueues with a ROM struct as an argument
- **THEN** the enqueue returns `Failure[:unserializable_args, message]`

#### Scenario: A non-finite float
- **WHEN** a caller enqueues with `Float::INFINITY`
- **THEN** the enqueue returns `Failure[:unserializable_args, message]`

### Requirement: Contracts on enqueue and before running
A job MAY declare a dry-schema JSON contract. The contract SHALL check arguments on enqueue and
again before the job runs, and the job SHALL store only what the contract returns.

#### Scenario: Invalid arguments
- **WHEN** a job requires `user_id` to be an integer and is enqueued with `user_id: "x"`
- **THEN** the enqueue returns `Failure[:invalid_args, errors]`

#### Scenario: Undeclared keys
- **WHEN** a job's contract declares only `user_id`, and the caller also passes `note`
- **THEN** the stored arguments contain only `user_id`

### Requirement: Opt-in serializers
The provider's `serializers` setting SHALL add argument types. A serializer SHALL respond to `key`,
`match?(value)`, `dump(value)` and `load(dumped)`. `Serializers::ALL` SHALL provide `Time`, `Date`,
`BigDecimal` and `Symbol`.

#### Scenario: Passing a Time
- **WHEN** `serializers` includes `Serializers::Time`, and a job is enqueued with a `Time`
- **THEN** the job receives an equal `Time` when it runs
