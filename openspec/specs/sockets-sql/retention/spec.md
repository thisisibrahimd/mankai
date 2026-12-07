# sockets-sql/retention Specification

## Purpose

Keeps the messages table small by trimming old rows in batches.

## Requirements

### Requirement: Trimming
Every `trim_every` publishes, the backend SHALL delete up to `trim_batch_size` rows older than
`retention`, oldest first, on a background thread (`:thread`) or inside `publish` (`:inline`).
`backend.trim` SHALL trim at once.

#### Scenario: Trimming on demand
- **WHEN** an operator calls `Hanami.app["sockets.backend"].trim`
- **THEN** up to `trim_batch_size` rows older than `retention` are deleted

### Requirement: Trim threads in publishing processes
A process that only publishes SHALL start its trim thread, in `:thread` mode, the first time it
trims.

#### Scenario: A job worker
- **WHEN** a job worker publishes its 100th message
- **THEN** it starts a trim thread
