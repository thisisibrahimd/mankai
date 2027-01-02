# Spec Delta

## Purpose

Defines immutable version history value objects, `ver_`-prefixed ULID identifiers, value normalization, secret redaction tracking, and payload validation rules.

## ADDED Requirements

### Requirement: Version value object
`Mankai::History::Version` SHALL be a `Data` value with members `id`, `item_type`, `item_id`, `version`, `event`, `tenant_id`, `state`, `changes`, `redacted_fields`, `actor_type`, `actor_id`, `reason`, `request_id`, `transaction_id`, `metadata`, `restored_from_version`, and `created_at` in that order, plus `destroyed?`. Every returned `Version` SHALL be deeply frozen, with `metadata` as a frozen `Hash` (never nil) and `created_at` as a UTC `Time` truncated to whole microseconds.

#### Scenario: Recorded version shape
- **WHEN** a caller records a create version for a document
- **THEN** `version.to_h.keys` matches the 17 member names in order
- **AND** `version.state.frozen?`, `version.metadata.frozen?`, and `version.created_at.nsec % 1000 == 0` are true

### Requirement: Version and transaction identifiers
`Mankai::History::VERSION_ID` SHALL be `Mankai::ID::IdType.new(prefix: "ver")` and `TRANSACTION_ID` SHALL be `Mankai::ID::IdType.new(prefix: "htx")`. The recorder SHALL assign `Version#id` automatically; callers SHALL NOT supply `id` or `created_at`.

#### Scenario: Version id format
- **WHEN** a version is recorded
- **THEN** `version.id` matches `\Aver_[0-9a-hjkmnp-tv-z]{26}\z`

### Requirement: Item resolution and strict completeness
`Mankai::History::Item.resolve` SHALL accept an `Item`, a Hash with only `type`/`id` keys (explicit `Hash#key?`, rejecting unknown keys and Symbol/String collisions), an object with `history_item_type`/`history_item_id`, or an object with `id` (class basename as type). It SHALL always validate `type` (≤ 100) and `id` (≤ 255) as non-empty valid UTF-8 Strings without NUL bytes, even for pre-constructed `Item`s, raising `InvalidVersionError` otherwise.

#### Scenario: Integer id coerced on item
- **WHEN** `Item.resolve({type: :Document, id: 42})` is called
- **THEN** it returns an `Item` with frozen `type: "Document"` and `id: "42"`

#### Scenario: Incomplete item rejected
- **WHEN** `Item.resolve({type: "Document", id: nil})` or `Item.resolve(Item.new(type: "", id: "1"))` is called
- **THEN** `Mankai::History::InvalidVersionError` is raised with message starting `invalid item:`

### Requirement: JSON normalization and cycle protection
Values in `state`, `changes`, and `metadata` SHALL convert to JSON types: valid UTF-8 String, Integer, finite Float, true, false, nil, Array, Hash (nesting depth ≤ 32 from root 0, active-ancestor cycle guard allowing non-cyclic shared references), Symbol (`name`), Time/DateTime (UTC `%Y-%m-%dT%H:%M:%S.%6NZ`), Date (`%Y-%m-%d`), and finite BigDecimal (`to_s("F")`). Hash keys SHALL be UTF-8 normalized and collision-checked before redaction.

#### Scenario: Non-finite BigDecimal or cycle rejected
- **WHEN** `state` contains `BigDecimal("Infinity")` or a cyclic Hash
- **THEN** `Mankai::History::InvalidVersionError` is raised

### Requirement: Redaction and redacted_fields tracking
At every depth (top-level and nested), a key whose UTF-8 String matches `policy.redact` via `casecmp?` SHALL keep `nil` as `nil` and replace any non-nil value with `"[REDACTED]"` without inspecting it. Whenever a top-level attribute matches `redact` or contains any nested redacted key inside a Hash or Array at any depth, its top-level name SHALL appear in `Version#redacted_fields` (sorted unique frozen Array). `metadata` redaction SHALL NOT add to `redacted_fields`.

#### Scenario: Nested secret inside Array of Hashes marks top-level attribute redacted
- **WHEN** `state` is `{title: "Spec", webhooks: [{url: "https://a", api_key: "sk_live"}]}` with default redact keys
- **THEN** `version.state["webhooks"][0]["api_key"]` is `"[REDACTED]"`
- **AND** `version.redacted_fields` equals `["webhooks"]`

### Requirement: Payload size limit
Canonical JSON byte sizes of `state` (when non-nil), `changes`, and `metadata` SHALL each be at most `max_payload_bytes` (default `262_144`), measured after redaction. Any oversized payload SHALL raise `InvalidVersionError` naming the field without truncating.

#### Scenario: Oversized state rejected
- **WHEN** serialized `state` exceeds `max_payload_bytes`
- **THEN** `Mankai::History::InvalidVersionError` is raised with message starting `invalid state:` and nothing is stored
