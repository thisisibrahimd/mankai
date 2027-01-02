# Spec Delta

## Purpose

Defines the audit event: the immutable record of one action, its fields and id, the rules each field must satisfy, and how values are normalized and redacted before they are stored and hashed.

## ADDED Requirements

### Requirement: Event fields
`Mankai::Audit::Event` SHALL be a `Data` value with exactly these members, in this order: `id`, `occurred_at`, `action`, `actor_type`, `actor_id`, `target_type`, `target_id`, `tenant_id`, `request_id`, `ip_address`, `user_agent`, `changes`, `metadata`, `chain_key`, `sequence`, `prev_hash`, `event_hash`. Events returned by the gem SHALL be deeply frozen (see Requirement: Deep freeze).

#### Scenario: Reading a recorded event
- **WHEN** a caller records `action: "user.updated"` and reads the returned event
- **THEN** `event.to_h.keys` equals the 17 member names above, as Symbols, in that order
- **AND** `event.metadata.frozen?` is true

### Requirement: Deep freeze
Every member of a returned event, and every Hash, Array and String nested in `changes` and `metadata`, SHALL be frozen, built from copies, so later changes to the caller's objects cannot alter an event.

#### Scenario: Caller mutates its String
- **WHEN** a caller records `action: s` where `s = +"user.updated"`, then calls `s << "x"`
- **THEN** the event's `action` is still `"user.updated"` and frozen

### Requirement: Event ids
The recorder SHALL assign `id` with `Mankai::Audit::EVENT_ID.generate`, where `EVENT_ID` is `Mankai::ID::IdType.new(prefix: "aud")`. An id is `aud_` followed by a 26-character lowercase ULID, 30 characters in all. Callers SHALL NOT be able to supply `id`.

#### Scenario: Id format
- **WHEN** an event is recorded
- **THEN** its `id` matches `\Aaud_[0-9a-hjkmnp-tv-z]{26}\z`

### Requirement: Event time
The recorder SHALL set `occurred_at` to the configured clock's current time converted to UTC and truncated to whole microseconds. Callers SHALL NOT be able to supply `occurred_at`.

#### Scenario: Caller tries to set occurred_at
- **WHEN** a caller passes `occurred_at:` to `Recorder#record`
- **THEN** Ruby raises `ArgumentError` for an unknown keyword and nothing is stored

#### Scenario: Microsecond truncation
- **WHEN** the clock returns `Time.at(1_797_519_845, 123_456_789, :nsec, in: "UTC")`
- **THEN** the event's `occurred_at` equals `Time.at(1_797_519_845, 123_456, :usec, in: "UTC")`

### Requirement: Action format
`action` SHALL be a String of at most 100 characters matching `\A[a-z0-9_]+(\.[a-z0-9_]+)+\z`, that is two or more dot-separated segments such as `user.updated` or `billing.invoice.voided`. A Symbol SHALL be converted with `to_s` before the check.

#### Scenario: Symbol action
- **WHEN** a caller records `action: :"user.updated"`
- **THEN** the event's `action` is the String `"user.updated"`

#### Scenario: Invalid action
- **WHEN** a caller records `action: "UserUpdated"`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid action:`

### Requirement: Actor fields
Every event SHALL have a non-empty `actor_type` String of at most 100 characters. `actor_id` SHALL be nil or a non-empty String of at most 255 characters; an Integer id SHALL be converted with `to_s`. `Mankai::Audit::Actor::SYSTEM` SHALL be the actor with type `"system"` and id nil.

#### Scenario: Integer actor id
- **WHEN** a caller records with `actor: {type: "User", id: 42}`
- **THEN** the event has `actor_type` `"User"` and `actor_id` `"42"`

#### Scenario: No actor available
- **WHEN** a caller records without `actor:` and the current context has no actor
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid actor:`

### Requirement: Target fields
`target_type` (at most 100 characters) and `target_id` (at most 255 characters) SHALL both be nil or both be non-empty Strings.

#### Scenario: Target without id
- **WHEN** a caller records with `target: {type: "User", id: nil}`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid target:`

#### Scenario: No target
- **WHEN** a caller records `action: "auth.login_failed"` without `target:`
- **THEN** the event has nil `target_type` and nil `target_id`

### Requirement: Request fields
`tenant_id` and `request_id` SHALL be nil or non-empty Strings of at most 255 characters; an Integer `tenant_id` SHALL be converted with `to_s`, and `tenant_id` SHALL NOT be `"__global__"`. `ip_address` SHALL be nil or a single IPv4 or IPv6 address without `/` or `%`, stored as `IPAddr.new(value).to_s`. `user_agent` SHALL be nil or a String truncated to its first 1024 characters. An empty String in any of these four fields SHALL be stored as nil.

#### Scenario: Invalid IP address
- **WHEN** the current context has `ip_address: "not-an-ip"` and an event is recorded
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid ip_address:`

#### Scenario: IPv6 normalization
- **WHEN** the context's `ip_address` is `"2001:DB8:0:0:0:0:0:1"`
- **THEN** the event's `ip_address` is `"2001:db8::1"`

#### Scenario: Long user agent
- **WHEN** the user agent is 2000 characters long
- **THEN** the stored `user_agent` is its first 1024 characters

### Requirement: Changes field
`changes` SHALL be nil or a Hash mapping attribute names to two-element Arrays `[old_value, new_value]`. Symbol keys SHALL become Strings. An empty Hash SHALL be stored as nil. Any other shape SHALL raise `InvalidEventError` with a message starting `invalid changes:`.

#### Scenario: Empty changes
- **WHEN** a caller records with `changes: {}`
- **THEN** the event's `changes` is nil

#### Scenario: Malformed changes
- **WHEN** a caller records with `changes: {name: "Janet"}`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid changes:`

### Requirement: Metadata field
`metadata` SHALL be a Hash with String keys at every depth; nil and an omitted argument mean `{}`, and a stored event never has nil. Symbol keys SHALL become Strings. In `changes` and `metadata`, a key that is neither String nor Symbol, or two keys equal once stringified, SHALL raise `InvalidEventError` naming the field.

#### Scenario: Default metadata
- **WHEN** a caller records without `metadata:`
- **THEN** the event's `metadata` equals `{}`

### Requirement: JSON value normalization
Values in `changes` and `metadata` SHALL become JSON types: valid UTF-8 String, Integer, finite Float, true, false, nil, Array and Hash (up to nesting depth 32) are kept; Symbol becomes its name; Time and DateTime become UTC `%Y-%m-%dT%H:%M:%S.%6NZ`; Date becomes `%Y-%m-%d`; finite BigDecimal becomes `to_s("F")`. Non-finite BigDecimal, cyclic or deeper structures, or anything else SHALL raise `InvalidEventError` naming the field.

#### Scenario: Time value in changes
- **WHEN** changes are `{"confirmed_at" => [nil, Time.utc(2026, 12, 17, 15, 4, 5)]}`
- **THEN** the stored changes are `{"confirmed_at" => [nil, "2026-12-17T15:04:05.000000Z"]}`

#### Scenario: Unsupported value
- **WHEN** metadata contains `Object.new`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

#### Scenario: Non-finite float or BigDecimal
- **WHEN** metadata contains `Float::NAN` or `BigDecimal("Infinity")`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

#### Scenario: Cyclic or overly nested payload
- **WHEN** metadata contains a cyclic Hash or nesting deeper than 32 levels
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

### Requirement: Payload size limit
The canonical JSON (see audit/integrity) of `changes` and, separately, of `metadata` SHALL each be at most `max_payload_bytes` bytes (default 65536), measured after redaction. A larger payload SHALL raise `InvalidEventError` naming the field; it SHALL NOT be truncated.

#### Scenario: Oversized metadata
- **WHEN** metadata's canonical JSON is 70000 bytes and the limit is the default
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

### Requirement: Redaction of secret keys
Before value conversion, size checks and hashing, every Hash key in `changes` or `metadata`, at any depth, whose String form equals an entry of `redact_keys` ignoring case (`casecmp?`) SHALL have its value replaced by `"[REDACTED]"` without inspecting it. In `changes`, a redacted attribute's value SHALL become `["[REDACTED]", "[REDACTED]"]`.

#### Scenario: Password change is redacted
- **WHEN** a caller records `changes: {"password" => ["old", "new"]}` with default settings
- **THEN** the stored changes are `{"password" => ["[REDACTED]", "[REDACTED]"]}`

#### Scenario: Nested metadata key is redacted
- **WHEN** metadata is `{"request" => {"Api_Key" => "abc"}}`
- **THEN** the stored metadata is `{"request" => {"Api_Key" => "[REDACTED]"}}`

### Requirement: Default redact keys
`Mankai::Audit::DEFAULT_REDACT_KEYS` SHALL be the frozen Array `password`, `password_confirmation`, `password_digest`, `token`, `access_token`, `refresh_token`, `secret`, `api_key`, `private_key`, `otp`. Apps SHALL be able to replace the list through the `redact_keys` setting.

#### Scenario: Extending redact keys
- **WHEN** the provider sets `config.redact_keys = Mankai::Audit::DEFAULT_REDACT_KEYS + ["ssn"]`
- **THEN** a metadata value under key `"ssn"` is stored as `"[REDACTED]"`

### Requirement: Valid UTF-8 text
Every String in an event (members and nested values) SHALL be valid UTF-8; other Strings SHALL raise `InvalidEventError` naming the field. Strings in other encodings that are valid SHALL be converted to UTF-8.

#### Scenario: Invalid bytes
- **WHEN** metadata contains `"\xFF".b`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

### Requirement: Reserved tenant
A `tenant_id` of `"__global__"` SHALL raise `InvalidEventError` with a message starting `invalid tenant_id:`, because that name is the global chain's key.

#### Scenario: Reserved name
- **WHEN** a caller records with `tenant_id: "__global__"`
- **THEN** `Mankai::Audit::InvalidEventError` is raised and nothing is stored

### Requirement: Key collisions
A Hash in `changes` or `metadata` with two keys that are equal once converted to Strings SHALL raise `InvalidEventError` naming the field.

#### Scenario: Symbol and String key
- **WHEN** metadata is `{a: 1, "a" => 2}`
- **THEN** `Mankai::Audit::InvalidEventError` is raised with a message starting `invalid metadata:`

### Requirement: Redacted values are never inspected
Redaction SHALL run before value conversion, so a value under a redacted key is replaced even when it could not be converted.

#### Scenario: Unconvertible secret
- **WHEN** metadata is `{"token" => Object.new}`
- **THEN** the event is stored with metadata `{"token" => "[REDACTED]"}`

