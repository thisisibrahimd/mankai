# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [Unreleased]

### Added

- `Mankai::Cache` with `read`, `write`, `fetch` (with `force`, `skip_nil` and `race_condition_ttl`), `exist?`, `delete`, the `_multi` variants, `increment`, `decrement`, `clear` and `cleanup`.
- Keys from strings, symbols, numbers, times, arrays, hashes and objects with `cache_key`; entry versions, including from `cache_version`; namespaces and shortened long keys.
- Marshal and JSON serializers, and compression of large values.
- Memory, file and null stores, the `Store` contract, and shared RSpec examples for stores.
- A dry-system provider source registering the `"cache"` component, a `cache` template helper, and events on the app's notifications bus.
