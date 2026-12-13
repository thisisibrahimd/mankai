# sockets-sql/backend Specification

## Purpose

Provides a SQL table backend for mankai-sockets, so broadcasts reach subscribers in every process
that uses the database, on PostgreSQL, MySQL, MariaDB and SQLite.

## Requirements

### Requirement: Backend options
`Mankai::Sockets::SQL.backend` SHALL accept `gateway` (`"db.gateway"`), `table`
(`:sockets_messages`), `polling_interval` (0.1), `batch_size` (500), `retention` (86,400),
`trim_every` (100), `trim_batch_size` (200), `trim` (`:thread`), `silence_polling` (`true`) and
`late_commit_window` (5). Numbers SHALL be greater than zero.

#### Scenario: An invalid option
- **WHEN** `polling_interval` is 0
- **THEN** the provider raises `Mankai::Sockets::ConfigurationError` when it starts

#### Scenario: An invalid late commit window
- **WHEN** `late_commit_window` is 0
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

### Requirement: Late commits
The listener SHALL deliver a row on a watched stream when its transaction commits within
`late_commit_window` seconds of inserting it, even when rows with higher ids were delivered first.
It SHALL deliver each row at most once.

#### Scenario: Two transactions committing out of order
- **WHEN** transaction A publishes to `chat:1` and gets the lower id, transaction B publishes to
  `chat:1` and commits, and A commits one second later
- **THEN** subscribers to `chat:1` receive B's message, then A's message, each once

#### Scenario: A transaction open longer than the window
- **WHEN** a transaction publishes to `chat:1` and commits 10 seconds later, with
  `late_commit_window` of 5, after rows with higher ids were delivered
- **THEN** subscribers might not receive its message

#### Scenario: A row polled again
- **WHEN** the listener reads a row it already delivered while re-reading the window
- **THEN** it doesn't deliver the row again
