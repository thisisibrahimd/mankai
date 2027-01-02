# Spec Delta

## Purpose

Defines immutable per-`item_type` tracking policies (`only`, `except`, `redact`, `skip_unchanged`) and the pure `Mankai::History.diff` attribute comparison helper.

## ADDED Requirements

### Requirement: TypePolicy configuration
`Mankai::History::TypePolicy` SHALL be a `Data` value with defaults `only: nil`, `except: DEFAULT_IGNORED_KEYS`, `redact: DEFAULT_REDACT_KEYS`, and `skip_unchanged: true`. `PolicyRegistry` SHALL validate both `TypePolicy` and Hash entries, reject unknown Hash keys, empty/invalid `item_type` keys, and duplicate String/Symbol `item_type` keys with `ConfigurationError`.

#### Scenario: Per-type policy overrides defaults
- **WHEN** a recorder is configured with `policies: {"Document" => {except: [:search_vector], skip_unchanged: false}}`
- **THEN** `Document` ignores `search_vector` and records unchanged updates, while other item types inherit recorder defaults

#### Scenario: Invalid policy key rejected
- **WHEN** a policy Hash contains unknown key `:max_age` or duplicate keys `"Doc"` and `:Doc`
- **THEN** `Mankai::History::ConfigurationError` is raised

### Requirement: Default ignored and redacted keys
`Mankai::History::DEFAULT_IGNORED_KEYS` SHALL be the frozen Array `%w[updated_at lock_version]`. `Mankai::History::DEFAULT_REDACT_KEYS` SHALL be the frozen Array `%w[password password_confirmation password_digest token access_token refresh_token secret api_key private_key otp]`. `only` SHALL be applied before `except`.

#### Scenario: Default ignored key omitted
- **WHEN** only `updated_at` changes in `record_update` with default policies
- **THEN** `changes` is empty and `record_update` returns `Success(nil)` without storing a version

### Requirement: Pure diff helper
`Mankai::History.diff(before, after, only: nil, except: nil)` SHALL accept nil (treated as `{}`) or non-Array/non-Enumerator objects whose `to_h` returns a `Hash` (raising `ArgumentError` otherwise or for invalid `only`/`except`), require String or Symbol top-level keys (raising `ArgumentError` on other key types or collisions), apply `only` then `except`, and return a sorted Hash mapping keys where `before_val != after_val` to `[before_val, after_val]`.

#### Scenario: Comparing two hashes
- **WHEN** `Mankai::History.diff({title: "A", count: 1}, {title: "B", count: 1})` is called
- **THEN** it returns `{"title" => ["A", "B"]}`

#### Scenario: Array and invalid inputs raise ArgumentError
- **WHEN** `Mankai::History.diff([1, 2], {})` or `Mankai::History.diff({1 => "a"}, {})` is called
- **THEN** `ArgumentError` is raised
