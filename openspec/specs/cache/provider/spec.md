# cache/provider Specification

## Purpose

Registers a configured `Mankai::Cache` instance as the `cache` component of a Hanami app, and
defines how the cache can be built without Hanami.

## Requirements

### Requirement: The cache component
The `mankai_cache` provider SHALL register a `Mankai::Cache` instance as the `"cache"` component,
and SHALL call its `close` when the provider stops.

#### Scenario: Injecting the cache
- **WHEN** a class includes `Deps["cache"]`
- **THEN** it receives the configured cache

### Requirement: Provider settings and defaults
The provider SHALL accept `store` (`:memory`), `store_options` (`{}`), `namespace` (`nil`),
`expires_in` (`nil`), `serializer` (`:marshal`), `compress` (`true`), `compress_threshold` (1024),
`max_key_size` (250), `notifications_key` (`"notifications"`) and `clock` (`-> { Time.now }`).

#### Scenario: No default lifetime
- **WHEN** `expires_in` isn't set, and an entry is written without one
- **THEN** it stays until the store evicts or deletes it

### Requirement: Store selection
`store` SHALL accept `:memory`, `:file` or `:null`, a store object responding to `read` and
`write`, or a factory called with the container. Any other value SHALL raise `ConfigurationError`.

#### Scenario: An unknown store
- **WHEN** `store` is `:redis`
- **THEN** the provider raises `Mankai::Cache::ConfigurationError`

### Requirement: Built-in store options
`store_options` SHALL configure built-in stores: `size:` for `:memory` (default 32 MiB) and `path:`
for `:file` (default the app's `tmp/cache`). They SHALL be ignored for store objects and factories.

#### Scenario: A file store in Hanami
- **WHEN** `store` is `:file` without `store_options`
- **THEN** entries are written under the app's `tmp/cache`

### Requirement: Namespace
With `namespace` set, every key SHALL be stored as the namespace, a colon, and the key.

#### Scenario: Sharing a store
- **WHEN** `namespace` is `"bookshelf"`, and `"books/1"` is written
- **THEN** it is stored as `"bookshelf:books/1"`

### Requirement: Use without Hanami
`Mankai::Cache.new` SHALL accept `store:`, `namespace:`, `expires_in:`, `max_key_size:`, `clock:`
and `coder:`, and SHALL default to a memory store.

#### Scenario: A plain Ruby cache
- **WHEN** a script calls `Mankai::Cache.new(expires_in: 300)`
- **THEN** it gets a cache backed by a memory store
