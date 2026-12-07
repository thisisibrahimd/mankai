# sockets-sql/backend Specification

## Purpose

Provides a SQL table backend for mankai-sockets, so broadcasts reach subscribers in every process
that uses the database, on PostgreSQL, MySQL, MariaDB and SQLite.

## Requirements

### Requirement: Backend options
`Mankai::Sockets::SQL.backend` SHALL accept `gateway` (`"db.gateway"`), `table`
(`:sockets_messages`), `polling_interval` (0.1), `batch_size` (500), `retention` (86,400),
`trim_every` (100), `trim_batch_size` (200), `trim` (`:thread`) and `silence_polling` (`true`).
Numbers SHALL be greater than zero.

#### Scenario: An invalid option
- **WHEN** `polling_interval` is 0
- **THEN** the provider raises `Mankai::Sockets::ConfigurationError` when it starts

### Requirement: Publishing in the caller's transaction
`publish` SHALL insert a row through the app's connection, joining and rolling back with the
caller's transaction, and SHALL NOT need a listener.

#### Scenario: A rolled-back broadcast
- **WHEN** a transaction broadcasts and then rolls back
- **THEN** no subscriber receives the message

### Requirement: Stored rows
Each row SHALL store the stream name, a signed integer from the first 8 bytes of its SHA-256
digest, the JSON payload in a `TEXT` column, and the creation time.

#### Scenario: Looking up a stream
- **WHEN** the listener polls for `chat:1`
- **THEN** it queries by the stream's digest integer

### Requirement: Listening
A process serving connections SHALL start one listener thread on its first connection, polling for
rows with higher ids on watched streams, and SHALL check the stored stream name before delivering.
Publishing-only processes SHALL start no listener.

#### Scenario: A digest collision
- **WHEN** two stream names share a digest integer
- **THEN** each message is delivered only to its own stream's subscribers

### Requirement: Poll failures
When a poll fails, the listener SHALL publish `mankai.sockets.error` and retry with a growing delay
of up to 5 seconds.

#### Scenario: The database restarts
- **WHEN** polls fail while the database restarts
- **THEN** the listener retries with backoff and resumes when it's back

### Requirement: Migration
The `create_mankai_sockets_messages` migration SHALL be idempotent and SHALL be written by
`hanami sockets install --backend=sql`.

#### Scenario: Running it twice
- **WHEN** the migration runs and the table exists
- **THEN** it does nothing
