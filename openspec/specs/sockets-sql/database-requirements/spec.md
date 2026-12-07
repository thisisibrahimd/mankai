# sockets-sql/database-requirements Specification

## Purpose

Defines the connection needs of the SQL socket backend and the boot warnings that point to
misconfigured databases.

## Requirements

### Requirement: Silenced polling
With `silence_polling`, the listener SHALL poll through a second pool built from the same
settings, without loggers. Without it, it SHALL poll through the app's pool.

#### Scenario: A clean SQL log
- **WHEN** `silence_polling` is true
- **THEN** polls don't appear in the app's SQL log

### Requirement: Boot warnings
When the provider starts, the backend SHALL log a warning naming the setting to change when the
pool is smaller than `executor_threads` plus one, a MySQL or MariaDB connection lacks fractional
seconds, or a SQLite connection lacks a busy handler. It SHALL never change connection settings.

#### Scenario: A small pool
- **WHEN** `executor_threads` is 4 and the pool allows 4 connections
- **THEN** a warning asks to raise `max_connections`
