# cache/view-helper Specification

## Purpose

Caches fragments of Hanami view templates with a `cache` helper that reuses the cache's keys and
options.

## Requirements

### Requirement: Caching a fragment
`Mankai::Cache::ViewHelpers#cache(key, **options)` SHALL accept `fetch`'s options, store the
fragment under `"views/"` plus the key, and return the HTML marked as safe.

#### Scenario: A book card
- **WHEN** a template wraps a card in `cache ["v1", book]` and the book's `cache_key` is `books/1`
- **THEN** the fragment is stored as `"views/v1/books/1"`

### Requirement: Cache from the view context
The helper SHALL read the cache from the view context's `cache` method, and SHALL raise
`ConfigurationError` when the context has none.

#### Scenario: A context without the cache
- **WHEN** a template calls `cache` and the context doesn't include `Deps["cache"]`
- **THEN** the helper raises `Mankai::Cache::ConfigurationError`

### Requirement: Same key rules
The helper's key SHALL follow the cache's key rules, and SHALL NOT include template changes.

#### Scenario: A struct without cache_key
- **WHEN** a template passes a struct without `cache_key`
- **THEN** the helper raises `InvalidKeyError`
