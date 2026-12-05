# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.1.0]

### Added

- `Mankai::Cache` with `read`, `write`, `fetch` (with `force`, `skip_nil` and `race_condition_ttl`), `exist?`, `delete`, the `_multi` variants, `increment`, `decrement`, `clear` and `cleanup`.
- Keys from strings, symbols, numbers, times, arrays, hashes and objects with `cache_key`; entry versions, including from `cache_version`; namespaces and shortened long keys.
- Marshal and JSON serializers, and compression of large values.
- Memory, file and null stores, the `Store` contract, and shared RSpec examples for stores.
- A dry-system provider source registering the `"cache"` component, a `cache` template helper, and events on the app's notifications bus.
- Values the serializer cannot dump (such as ROM structs with `:marshal`) raise `Mankai::Cache::SerializationError`, which says to cache plain data such as `to_h` instead, rather than a bare `TypeError`.

### Fixed

- Non-String versions (e.g. `version: 3`) now match on `read`, `fetch`, `exist?`, `read_multi` and `fetch_multi`; versions are compared as Strings.
- A Time in a cache key is no longer converted to UTC in place; the caller's Time is left unchanged.
- Events for failed operations now include `time:` as well as `exception:`, so subscribers that read `event[:time]` no longer raise `KeyError` and hide the original error.
