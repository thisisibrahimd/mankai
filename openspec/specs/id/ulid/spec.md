# id/ulid Specification

## Purpose

Generates and parses lowercase ULIDs: 128-bit identifiers that sort by creation time and are
written as 26 lowercase Crockford base32 characters.

## Requirements

### Requirement: Lowercase canonical form
A generated ULID SHALL be exactly 26 characters from the lowercase Crockford base32 alphabet
`0123456789abcdefghjkmnpqrstvwxyz`, and its first character SHALL be between `0` and `7`.

#### Scenario: Generating a ULID
- **WHEN** an app generates a ULID
- **THEN** the result is 26 characters long
- **AND** every character is in the lowercase Crockford alphabet
- **AND** it contains no uppercase letters

### Requirement: Time component
The first 48 bits of a ULID SHALL encode the generation time in milliseconds since the Unix
epoch, and the library SHALL return that time for any valid ULID.

#### Scenario: Reading the creation time
- **WHEN** a ULID is generated at 2026-12-07T10:00:00.123Z
- **THEN** reading its time returns 2026-12-07T10:00:00.123Z

### Requirement: Ordering by creation time
ULIDs generated in different milliseconds SHALL sort by generation time when compared as strings.

#### Scenario: Comparing ULIDs from different milliseconds
- **WHEN** ULID A is generated at time T and ULID B at time T plus 1 millisecond
- **THEN** A sorts before B in a byte-wise string comparison

### Requirement: Monotonic within one process
ULIDs generated in the same millisecond by one process SHALL be strictly increasing, including
when they are generated from several threads. A forked child SHALL NOT continue its parent's
monotonic state, so it never generates an id that the parent also generates.

#### Scenario: A burst of ULIDs in one millisecond
- **WHEN** 1,000 ULIDs are generated with the clock fixed to one millisecond, across 4 threads
- **THEN** all 1,000 are unique
- **AND** sorting them gives the order in which they were generated

#### Scenario: A forked child in its parent's last millisecond
- **WHEN** a process generates a ULID, forks, and both processes generate again in the same
  millisecond
- **THEN** the child's ULID differs from every ULID the parent generates

#### Scenario: Random part overflows within a millisecond
- **WHEN** incrementing the random part would overflow 80 bits within one millisecond
- **THEN** generation raises an error instead of returning a duplicate or out-of-order ULID

### Requirement: Deterministic generation
The library SHALL generate a ULID from a caller-supplied time and source of randomness, and the
same inputs SHALL always produce the same ULID.

#### Scenario: Replaying a generation
- **WHEN** a ULID is generated twice from the same time and two random sources seeded identically
- **THEN** both ULIDs are equal

### Requirement: Default randomness
Without a caller-supplied source, the 80 random bits SHALL come from a cryptographically secure
random number generator.

#### Scenario: Generating without a random source
- **WHEN** an app generates a ULID with no random source
- **THEN** the random bits come from the system's secure random generator

### Requirement: Parsing
Parsing SHALL return `Success` with the ULID for a valid lowercase ULID, and `Failure` with a
reason for any other input. Parsing SHALL accept only the lowercase canonical form.

#### Scenario: Parsing a valid ULID
- **WHEN** an app parses `01jf8x6r3k9q2m5v7w4y0z1a2b`
- **THEN** the result is `Success` with that ULID

#### Scenario: Parsing an uppercase ULID
- **WHEN** an app parses `01JF8X6R3K9Q2M5V7W4Y0Z1A2B`
- **THEN** the result is `Failure(:not_lowercase)`

#### Scenario: Parsing invalid input
- **WHEN** an app parses a string of the wrong length, with characters outside the alphabet, or
  starting with a character above `7`
- **THEN** the result is `Failure` naming the problem: `:invalid_length`, `:invalid_character`
  or `:overflow`

### Requirement: Normalising other forms
The library SHALL offer an explicit normalisation that converts an uppercase or mixed-case ULID to
the lowercase canonical form, and SHALL never normalise implicitly while parsing.

#### Scenario: Normalising an uppercase ULID
- **WHEN** an app normalises `01JF8X6R3K9Q2M5V7W4Y0Z1A2B`
- **THEN** the result is `Success("01jf8x6r3k9q2m5v7w4y0z1a2b")`

### Requirement: Binary conversion
The library SHALL convert a ULID to and from its 16-byte binary form without losing information.

#### Scenario: Round trip through bytes
- **WHEN** a ULID is converted to 16 bytes and back
- **THEN** the result equals the original ULID
