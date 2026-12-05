# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Break Versioning](https://www.taoensso.com/break-versioning).

## [0.1.0]

### Added

- A SQL backend that carries broadcasts between processes through a messages table, with publisher-side writes that join the caller's transaction.
- A per-process polling listener with a quiet connection pool, per-stream cursors, collision checks and error backoff.
- Retention trimming by age, in a background thread or inline, with warnings for pool size, time precision and SQLite locking.
- A dry-schema options validator, a factory with gateway resolution, a migration installer and a `hanami sockets install --backend=sql` hook.

### Fixed

- A stream only receives messages published after it started being watched: the listener no longer delivers retained messages to a newly subscribed stream.
