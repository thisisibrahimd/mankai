# jobs-sql/databases Specification

## Purpose

Lists the databases the SQL jobs backend supports and the connection settings each one needs for
correct timing and locking.

## Requirements

### Requirement: Supported databases
The backend SHALL support PostgreSQL 9.5 or later, MySQL 8 or later, MariaDB 10.6 or later, and
SQLite 3, and its test suite SHALL run on each of them.

#### Scenario: Running on MariaDB
- **WHEN** an app points the backend at MariaDB 12
- **THEN** jobs are enqueued, claimed and finished as on PostgreSQL

### Requirement: Fractional seconds on MySQL and MariaDB
On MySQL and MariaDB, the backend SHALL log a warning at boot when the connection lacks
`fractional_seconds=true`. With the option on, the controls migration SHALL convert time columns to
microsecond precision.

#### Scenario: A URL without the option
- **WHEN** the app boots with `mysql2://host/db` and no `fractional_seconds`
- **THEN** a warning explains that times are stored in whole seconds

### Requirement: SQLite busy handler
On SQLite, the backend SHALL NOT change the app's connection settings, SHALL log a warning at boot
until the connection has an `after_connect` handler, and SHALL give its own polling connections a
busy handler.

#### Scenario: A SQLite app without a handler
- **WHEN** the app's SQLite connection has no `after_connect`
- **THEN** a warning at boot explains how to set `busy_handler_timeout`

### Requirement: MySQL locking behaviour
On MySQL and MariaDB, transactions SHALL use `READ COMMITTED`, concurrency slots SHALL be created
with an atomic insert-if-absent, unique jobs SHALL be inserted in key order, and deadlocks SHALL be
retried up to 5 times outside a caller's own transaction.

#### Scenario: A deadlock inside the caller's transaction
- **WHEN** an enqueue joins the caller's open transaction and the database reports a deadlock
- **THEN** the enqueue returns `Failure[:backend_error, error]` without retrying
