# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.1.0]

### Added

- A SQL store for mankai-cache (PostgreSQL, MySQL 8+, MariaDB, SQLite): entries found by a 64-bit key hash, upserted, and expired oldest-first by age, entry count or total size in a background thread or inline.
- An idempotent migration, with `Migration.install` and `Migration.apply`.
- A warning at boot when a SQLite connection would stall other threads while waiting for a lock, with the one-line fix.
- `Migration.install` takes `gateway:` (e.g. `gateway: :cache`) to write the migration into `config/db/<gateway>_migrate`, for a cache table in a separate Hanami database.
