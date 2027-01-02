# jobs-sql/transaction-database Specification

## Purpose
Exposes the database connection on which the SQL backend commits transactional jobs, so other
gems can write in the same transaction as a job's completion.

## Requirements

### Requirement: Transaction database is exposed
The SQL backend SHALL expose the `Sequel::Database` object on which transactional jobs finish, as
`transaction_database`.

#### Scenario: Writing in a transactional job's commit
- **WHEN** a transactional job inserts a row through the backend's `transaction_database` and
  then fails
- **THEN** the row is rolled back together with the job's completion

#### Scenario: A transactional job that succeeds
- **WHEN** a transactional job inserts a row through `transaction_database` and enqueues another
  job
- **THEN** the row, the new job, and the job's completion become visible together, in one commit

### Requirement: Same object as the app's connection
`transaction_database` SHALL be the database the backend's `gateway` setting resolves to, never
the silent polling copy or a wake-up listener connection.

#### Scenario: Silent polling enabled
- **WHEN** the backend is configured with `silence_polling: true`
- **THEN** `transaction_database` is the app's gateway database, not the polling copy

#### Scenario: Worker wake-ups enabled
- **WHEN** the backend wakes idle workers with PostgreSQL `NOTIFY` or a SQLite watcher
- **THEN** `transaction_database` is the app's gateway database, not the wake-up listener connection

### Requirement: Sibling configuration readers
The SQL backend SHALL expose read-only `@api private` readers `in_transaction_mode` and
`on_hung_mode` alongside `transaction_database` so sibling gems (such as `mankai-workflows`) can
verify required SQL backend settings without reading internal `options` hashes directly.

#### Scenario: Reading transaction and hung-run modes
- **WHEN** a sibling gem inspects a configured SQL backend
- **THEN** `in_transaction_mode` returns `:join` or `:after_commit` and `on_hung_mode` returns `:report` or `:restart`
