# Spec Delta

## Purpose

Define mankai-authz-sql: the Sequel store, exact table and collation rules, portable reads and writes, locking and cleanup, verified snapshot isolation, deterministic concurrency tests, and the migration installer.

## ADDED Requirements

### Requirement: Store factory and constructor
`Mankai::Authz::SQL.store(gateway: "db.gateway", table: :authz_tuples, logger_key: "logger")` SHALL return a factory `->(container) { Store.new(db:, table:) }`, resolving the gateway from a container key, ROM gateway, or `Sequel::Database`. On SQLite without an `after_connect` busy handler, it SHALL emit a structured warning (`Hanami::UniversalLogger`-compatible kwargs tagged `"mankai-authz-sql"` via `logger_key` when present, falling back to `$stderr.write` — never `Kernel#warn`, matching `mankai-cache-sql`) without replacing the connection. `Store.new(db:, table:)` is public and strictly validates `table` as a `Symbol` or `Sequel::SQL::QualifiedIdentifier` with valid identifier components (raising `ConfigurationError` otherwise). Every operation on one Store instance MUST use its configured `db` and table.

#### Scenario: Qualified table
- **WHEN** `Store.new(db:, table: Sequel[:tenant_a][:authz_tuples])` is built
- **THEN** every query and mutation uses that qualified table

#### Scenario: SQLite without busy handler
- **WHEN** the gateway is SQLite without an `after_connect` busy handler
- **THEN** a structured warning is logged via the container logger (or `$stderr.write` fallback, never `Kernel#warn`) and no connection is replaced

### Requirement: Table, byte collations, and useful indexes
The migration SHALL create the exact columns (including `size: 64` for `object_namespace`, `relation`, `subject_namespace`, `subject_relation` and `size: 255` for `object_key`, `subject_key`) and three indexes in design §5.2, including unique key, subject and `(expires_at,id)` indexes. Text SHALL use byte-exact no-padding collations (`ascii`/`ascii_bin` for the 4 ASCII name columns and `utf8mb4` byte-exact no-padding for the 2 key columns on MySQL-family adapters so the 6-column composite index stays under 3,072 bytes) with explicit `ENGINE=InnoDB`; MariaDB is selected by `mariadb?`. `Migration.render` SHALL validate `table` against `/\A[a-z][a-z0-9_]*\z/`, index length `<= 63`, and `migration_dsl` against `%w[ROM::SQL Sequel]` (raising `ConfigurationError` otherwise), and include an editable-migration header comment; `Migration.apply` SHALL build `Sequel.migration` directly in Ruby (never `eval`). Existing MySQL-family tables SHALL prove InnoDB lazily once per `Store` instance (mutex-guarded, using `TABLE_SCHEMA = DATABASE()` for unqualified tables) before tuple access. Locale-dependent or padding collations and nontransactional engines are forbidden.

#### Scenario: Two tables in one database
- **WHEN** the default table and a second table are installed in one SQLite database
- **THEN** both exist with distinct key, subject, and expiry index names

#### Scenario: Invalid table name or migration DSL
- **WHEN** `render` is given a table name not matching `/\A[a-z][a-z0-9_]*\z/`, giving an index name over 63 characters, or a `migration_dsl` outside `%w[ROM::SQL Sequel]`
- **THEN** `ConfigurationError` is raised before ERB rendering

#### Scenario: Adapter collation, column sizes, and engine selection
- **WHEN** the migration is rendered or applied on each adapter
- **THEN** the four name columns have `size: 64` and the two key columns have `size: 255`; MySQL uses `ascii_bin` + `utf8mb4_0900_bin`, MariaDB selected through `mariadb?` uses `ascii_bin` + `utf8mb4_nopad_bin`, PostgreSQL uses `COLLATE "C"`, SQLite uses `BINARY`, and every MySQL-family table declares `utf8mb4` and `ENGINE=InnoDB`

#### Scenario: Existing nontransactional table is rejected before tuple access
- **WHEN** a custom MySQL-family table is missing, ambiguous, or uses an engine other than InnoDB
- **THEN** the first tuple-accessing public Store operation raises `ConfigurationError` before tuple SELECT or mutation (without marking the Store verified); provider start performs no query, and empty/no-op fast paths issue neither metadata nor tuple queries

#### Scenario: Expiry index matches cleanup order
- **WHEN** the installed indexes are inspected
- **THEN** `<table>_expires_at` leads with `expires_at` and includes `id` second, matching `ORDER BY expires_at, id`

### Requirement: Valid UTF-8 and raw-SQL distinction matrix
Every tuple-row input String SHALL be valid UTF-8; invalid input raises `ArgumentError` before SELECT or mutation, while invalid physical data raises `StorageFormatError` (identifying table and primary `id`, using a targeted error-path `MIN(id)` query on `SELECT DISTINCT`/covering reads, and preserving `cause`). Raw-SQL uniqueness, exact SELECT and ordering examples SHALL cover composed/decomposed, case and trailing-space pairs. Trailing-space fixtures are raw-SQL-only; Store decoding raises `StorageFormatError`. Store-level distinction examples use only valid case/composed pairs. See design §§5.2 and 5.5.

#### Scenario: Composed and decomposed ids
- **WHEN** raw SQL inserts otherwise identical rows with composed and decomposed forms of the same visible id
- **THEN** both persist and authorization reads cannot confuse one with the other on any matrix adapter

#### Scenario: Case distinction through the Store
- **WHEN** valid rows for `user:Alice` and `user:alice` are compared
- **THEN** both persist and `direct?` for `user:Alice` does not match `user:alice`

#### Scenario: Trailing spaces are raw-SQL-only fixtures
- **WHEN** raw SQL inserts an id pair differing only by a trailing space
- **THEN** raw uniqueness, exact SELECT and binary ordering keep them distinct without padding, while any Store operation that decodes the malformed row raises `StorageFormatError` rather than returning it

#### Scenario: Invalid UTF-8 input
- **WHEN** a String with invalid UTF-8 reaches the store boundary
- **THEN** `ArgumentError` is raised before INSERT or SELECT and no replacement character is stored

### Requirement: SQL reads implement the portable Store contract
SQL reads SHALL implement design §§4.4 and 5.4 exactly with zero `Sequel.lit` calls: whole-second floored UTC live predicates; one `SELECT 1 ... LIMIT 1` for direct exact and eligible-wildcard matching; normalized 500-triple chunks with per-chunk distinct, order, and limit then global merge, deduplication, sort, and limit; binary `object_key > after`; numeric `id > cursor ORDER BY id` with `limit+1` (returning an empty `Page` in Ruby when `cursor.to_i >= (1 << 63) - 1`); and one grouped, explicitly ordered stats query with conditional `Sequel.case` live and expired counts coerced with `.to_i`. Empty subjects issue no SELECT.

#### Scenario: Exact comparison
- **GIVEN** a tuple for `user:Alice`
- **WHEN** `direct?` is evaluated for `user:alice`
- **THEN** it returns false

#### Scenario: Many subjects and empty subjects
- **WHEN** `objects_with` receives 1,200 subjects and then zero subjects
- **THEN** the first call issues three chunk queries and the second issues no tuple query and returns `[]`

#### Scenario: Cursor probe and order
- **GIVEN** matching ids 4, 5, and 6
- **WHEN** `read` uses `cursor: "4"` and `limit: 1`
- **THEN** the SQL has `id > 4`, `ORDER BY id`, and a two-row probe; the Page contains id 5 and `next_cursor == "5"` because id 6 proved an extra row

#### Scenario: Stats are deterministic
- **WHEN** live and expired rows occur in several namespace and relation groups inserted out of order
- **THEN** one grouped query returns every group ordered by namespace and relation with each row counted exactly once as an `Integer`

### Requirement: UTC conversion without global timezone changes
SQL SHALL bind supplied `now` (floored to whole UTC seconds for all expiry predicates so MySQL/MariaDB `DATETIME(0)` sub-second rounding and SQLite `TEXT` format drift cannot misclassify live vs expired tuples), new `created_at`, and `expires_at` as UTC on every adapter. Timestamp columns are UTC wall-clock fields with whole-second expiry precision; String and Time-like driver values are rebuilt zone-independently with `Time.utc(...)` or equivalent. Never assign `ENV["TZ"]` or Sequel timezone globals. Timezone examples cover both driver types on all adapters in subprocesses or with complete save and restore, asserting unchanged globals. See design §5.3.

#### Scenario: Non-UTC process with a Time driver value
- **GIVEN** `TZ=America/New_York` and unchanged non-UTC Sequel global settings
- **WHEN** a tuple expiring at 2027-01-01 12:00:00 UTC is written and its driver returns a Time
- **THEN** it reads back as exactly that UTC instant, remains live at 11:59:59.900 UTC, expires at 12:00:00 UTC, and every global setting has its original value after the example

#### Scenario: String driver value
- **WHEN** an adapter returns the same timestamp as a String without a zone
- **THEN** its fields are interpreted as UTC rather than parsed in the process local zone

#### Scenario: Input instant is normalized once
- **WHEN** a `now` carrying a non-UTC offset is passed to a read, write, or cleanup
- **THEN** its UTC instant is used for every predicate and bind in that call without changing the process or Sequel timezone configuration

### Requirement: Atomic SQL upserts preserve identity and creation time
`write` SHALL delete by unique key, then upsert in batches of at most 500 in one same-connection transaction, following design §5.4. Inserts use UTC `now`; conflicts update only `expires_at`, never `id` or `created_at`; inserted count is deduplicated inputs. Standalone SQLite writes use `BEGIN IMMEDIATE`. Joined deferred transactions cannot be upgraded; docs require immediate mode before mutation, and busy errors propagate.

#### Scenario: Upsert on every database
- **GIVEN** a tuple inserted at `t1`
- **WHEN** the same key is written at `t2` with a new expiry
- **THEN** one row exists, its id and `created_at` remain those of `t1`, only expiry changes, and both results report `inserted: 1`

#### Scenario: Internal batches have one commit
- **WHEN** more than 500 inserts are written outside an app transaction
- **THEN** every delete and upsert batch is inside one transaction and no earlier batch is visible as an independently committed public write

#### Scenario: Nested SQLite write requirement
- **WHEN** documentation shows an app transaction containing authz writes on SQLite
- **THEN** it begins the transaction in immediate mode before any statement and explains that a deferred transaction may raise busy instead of being retried internally

### Requirement: Locked two-step delete_all batches
Each `delete_all` SHALL open or join a transaction, following design §5.4. Server batches select ids by the full predicate with `ORDER BY id`, `LIMIT`, and `FOR UPDATE`, then DELETE by ids AND that predicate; outer Writer transactions retain locks through the final probe. Standalone SQLite uses immediate transactions. Guarantee selected-equals-deleted and return actual affected rows. Subject matching follows the ordinary-Ref/wildcard/SubjectSet matrix.

#### Scenario: SQL contains selection lock and repeated predicate
- **WHEN** a server adapter executes a limited `delete_all(subject: ordinary_ref)` batch
- **THEN** its selection has the full subject predicate, id order, limit, and row lock, and its deletion has both the selected ids and that same predicate

#### Scenario: SQLite serializes the two steps
- **WHEN** standalone SQLite delete-all selects ids and then deletes them
- **THEN** both run in one immediate transaction, a second writer cannot commit between the steps, and the count equals the rows actually deleted

#### Scenario: Full batch does not prove exhaustion
- **GIVEN** `limit + 1` matching rows
- **WHEN** the first locked selection deletes exactly `limit` rows
- **THEN** the Writer performs another locked selection in the same outer transaction for the remaining row rather than returning early

### Requirement: Guarded deterministic delete_expired
`delete_expired` SHALL select expired ids by `(expires_at,id)` with limit in an opened or joined transaction, lock on servers or use immediate SQLite, then DELETE by ids AND the same expiry guard. Pre-guard renewals survive. Cleanup never backfills or replaces rows and reports actual deletions. If cleanup deletes first, a later Writer renewal MAY insert a fresh row. Queue/latch specs prove both orders; no hidden retries. See design §5.4.

#### Scenario: Permanent renewal survives the guard
- **GIVEN** an id selected while expired
- **WHEN** a deterministic test hook sets its `expires_at` to nil before the guarded delete step
- **THEN** that row is not deleted and the affected count excludes it

#### Scenario: Later expiry survives the guard
- **WHEN** the selected row instead receives `expires_at > now` before the delete step
- **THEN** it survives and no additional expired id is selected to replace it

#### Scenario: Renewal wins before cleanup
- **GIVEN** two connections and latches that hold cleanup until a concurrent renewal has committed
- **WHEN** cleanup is released
- **THEN** the renewed row is absent from the expired selection or fails the repeated guard and remains live

#### Scenario: Cleanup wins the lock order
- **WHEN** cleanup locks and deletes before a waiting Writer renewal can proceed
- **THEN** cleanup reports only its actual deletion and does not replace the row; the later renewal MAY upsert a fresh row with a new insertion position and `created_at`, and that renewed grant survives as a later write without a hidden retry

### Requirement: Store-owned and joined snapshot isolation
`snapshot` SHALL follow design §5.4’s adapter matrix: PostgreSQL `REPEATABLE READ`/`SERIALIZABLE`, MySQL-family `REPEATABLE READ` only, and stable SQLite with `PRAGMA read_uncommitted = 0`. Joined snapshots SHALL prove actual current isolation on the same connection using `current_setting`, `INNODB_TRX`, or the pragma. Weak/unknown levels, MySQL `SERIALIZABLE`, missing metadata, metadata access-denied errors (strictly MySQL/MariaDB error codes `1227`, `1142`, `1044`, letting disconnects/timeouts propagate unchanged), or dirty SQLite raise `SnapshotIsolationError` (preserving `cause`) before SELECT. Never switch connections.

#### Scenario: READ COMMITTED is rejected before reading
- **WHEN** `store.snapshot` joins a server app transaction at `READ COMMITTED` and the block attempts `direct?`
- **THEN** `SnapshotIsolationError` is raised and the query log contains no SELECT from the tuple table

#### Scenario: Unknown isolation fails closed
- **WHEN** an open server transaction's isolation cannot be determined
- **THEN** the same error is raised before an authorization read rather than assuming consistency

#### Scenario: Accepted isolation matrix
- **WHEN** store-owned and joined snapshots run at `REPEATABLE READ` on every server, additionally at `SERIALIZABLE` on PostgreSQL only, and in SQLite with `read_uncommitted = 0`
- **THEN** every repeated read is stable, authorization SELECTs remain non-locking, and the matrix labels adapter, transaction owner, and actual isolation

#### Scenario: One-transaction isolation cannot be inferred from session defaults
- **GIVEN** a MySQL-family session defaults to `REPEATABLE READ` but its open transaction is actually `READ COMMITTED`
- **WHEN** `store.snapshot` joins that transaction
- **THEN** the row selected with `TRX_MYSQL_THREAD_ID = CONNECTION_ID()` supplies the actual isolation and `SnapshotIsolationError` is raised before any tuple SELECT, even if session variables say `REPEATABLE READ`

#### Scenario: Missing current-transaction metadata fails closed
- **WHEN** a joined MySQL-family transaction has no unambiguous `INNODB_TRX` row, has not accessed InnoDB, or the role hits access-denied (`1227`/`1142`/`1044`) reading that metadata
- **THEN** `SnapshotIsolationError` is raised before any tuple SELECT (while unrelated network/disconnect errors propagate unchanged); missing privilege disables joined snapshots rather than weakening them

#### Scenario: SQLite dirty reads are rejected without mutation
- **WHEN** an owned or joined SQLite snapshot's connection has `PRAGMA read_uncommitted = 1`
- **THEN** `SnapshotIsolationError` is raised before any tuple SELECT and the pragma remains enabled because the Store never mutates it

#### Scenario: MySQL serializable is rejected
- **WHEN** a MySQL or MariaDB app transaction is `SERIALIZABLE`
- **THEN** `SnapshotIsolationError` is raised before any tuple SELECT rather than converting ordinary SELECTs into shared locks

### Requirement: Snapshot connection ownership and app rollback
A joined snapshot SHALL see the app's own uncommitted tuple and domain writes through the same connection, while another connection cannot see them before commit. `transaction` and `snapshot` return the block value and propagate block exceptions unchanged. Store-owned transactions roll back on exception; joined app transactions commit or roll back only under app control. An app rollback MUST remove both its domain and tuple writes, and a later snapshot MUST NOT observe rolled-back state.

#### Scenario: Own uncommitted writes are visible with a one-connection pool
- **GIVEN** a database pool limited to one connection and an accepted app transaction
- **WHEN** the app writes a tuple and checks it before commit through `store.snapshot`
- **THEN** the check sees the uncommitted tuple without requesting another connection or deadlocking the pool

#### Scenario: Other handle cannot see uncommitted writes
- **WHEN** a second Store handle reads before the app commits
- **THEN** it does not see the uncommitted tuple

#### Scenario: Rolled back
- **WHEN** a tuple and domain row are written in an app transaction that rolls back
- **THEN** neither remains and the next authorization snapshot sees neither

### Requirement: Deterministic snapshot concurrency and revoke proof
Snapshot specs SHALL use Queues or latches, never sleeps. `serialized writer` cells cover memory and non-WAL SQLite; `committed MVCC writer` cells cover servers and SQLite WAL. Both require stable repeated reads and later-snapshot visibility. The server/WAL matrix SHALL include design §5.4’s `viewer + banned` interleaving: no snapshot may combine old viewer with absent new banned to allow. Joined `READ COMMITTED` is rejected before reading.

#### Scenario: Serialized writer snapshot
- **GIVEN** memory or non-WAL SQLite has completed the first snapshot read and a latched writer has attempted its write
- **WHEN** the second read runs before the snapshot releases the writer and the writer is joined afterwards
- **THEN** both reads agree, no sleep or in-block join deadlocks the test, and the committed write appears only in the next snapshot

#### Scenario: Committed MVCC writer snapshot
- **GIVEN** a server or SQLite WAL snapshot and a second connection
- **WHEN** the second connection commits between latched first and second reads
- **THEN** both snapshot reads still agree and the next snapshot sees the commit

#### Scenario: Viewer and banned revoke cannot allow a phantom state
- **GIVEN** the initial and final denied states and forced interleaving described above
- **WHEN** the check runs at every accepted isolation level in the committed-MVCC matrix
- **THEN** it denies in both possible snapshots and never combines two database states into an allow

### Requirement: SQL errors and retry boundary
Unique violations, deadlocks, serialization failures, lock timeouts, and SQLite busy errors SHALL propagate from every store method. The SQL store MUST NOT swallow them, convert them to `Failure`, or retry inside an app transaction. Documentation MAY recommend an application or job retry only for a whole idempotent transaction, repeating domain work, validation, all delete selections, and all write batches; it MUST NOT recommend retrying one locked batch by itself.

#### Scenario: Deadlock despite sorted writes
- **WHEN** two sorted concurrent writes are forced by latches or a deterministic injected failure to deadlock
- **THEN** the database exception propagates and the documentation still describes sorting as reduction, not elimination

#### Scenario: Server write errors propagate
- **WHEN** a server adapter raises a unique violation, serialization failure, or lock timeout from a store operation
- **THEN** the identical exception escapes without a `Failure` conversion or internal app-transaction retry

#### Scenario: Busy error in a caller transaction
- **WHEN** SQLite raises busy during a joined deferred write transaction
- **THEN** the store performs no hidden retry and the caller must rerun the whole transaction using the documented immediate-write pattern

### Requirement: Verify handles only well-formed schema-disallowed rows
`verify` SHALL read `expired: true`, decode each physical row, then schema-validate well-formed Tuples. Schema-disallowed rows are findings and `--fix` MAY delete them through Writer. Malformed rows raise `StorageFormatError` naming table and id, abort before any finding in that batch is deleted, and are never skipped or auto-deleted. Docs distinguish drift from corruption and require backup, deliberate app-owned repair, and read-only re-verification. See design §5.3.

#### Scenario: Schema-disallowed row can be fixed
- **GIVEN** a grammatically valid tuple whose subject type is no longer allowed
- **WHEN** read-only verify and then `verify --fix` run
- **THEN** the first reports it without deletion and the second deletes it through the Writer

#### Scenario: Expired schema-disallowed row is still verified
- **WHEN** the well-formed disallowed tuple is expired at the verification instant
- **THEN** `expired: true` paging still reports it and optional fix can remove it

#### Scenario: Malformed physical row is never auto-deleted
- **GIVEN** a raw row with an invalid reference, invalid UTF-8, or malformed timestamp
- **WHEN** verify decodes it, with or without `--fix`
- **THEN** `StorageFormatError` identifies the table and id, the row remains untouched, it is not grouped as an ordinary schema reason, and no finding from its incompletely processed batch is deleted

#### Scenario: Manual repair documentation
- **WHEN** an operator follows the corruption section of the reconciliation guide
- **THEN** it provides a backup, inspection, deliberate repair-or-delete, and re-verification path rather than an automatic destructive fix

### Requirement: Query-plan and adapter test matrix
Local SQL specs SHALL run on SQLite; owner/CI runs real server cells for collations, distinctions, isolation, locks, MVCC, and plans, with explicit labels. Design §5.5’s EXPLAIN matrix is mandatory on representative data: direct key, subject index, cursor id order, delete key indexes, and expiry composite order. Equivalent covering plans are acceptable; avoidable selective full scans are not. Concurrency uses Queues/latches or labelled adapter-specific/injected-error specs, never sleeps.

#### Scenario: Direct lookup plan
- **WHEN** the matrix explains an exact object, relation, and subject lookup on representative data
- **THEN** the plan uses the unique key or an equivalent covering access path

#### Scenario: Subject lookup and object ordering plan
- **WHEN** the matrix explains a 500-subject `objects_with` chunk with `after`, distinct ids, order, and limit
- **THEN** the subject predicates use `<table>_by_subject` or an equivalent covering path and the query retains binary id order

#### Scenario: Delete and cleanup plans
- **WHEN** object delete, subject delete, and expiry selection plans are explained
- **THEN** object predicates use the unique key, subject predicates use the subject index, and expiry uses the composite expiry index or an equivalent plan without an avoidable separate id sort

#### Scenario: Cursor plan
- **WHEN** a filtered `read` after a cursor is explained
- **THEN** the generated query has numeric `id > cursor` and ascending id order and the plan uses the primary key or another planner-selected ordered access path where beneficial

#### Scenario: Matrix ownership is visible
- **WHEN** local and owner/CI runs report these examples
- **THEN** local output identifies memory and SQLite coverage, while server output identifies each adapter, isolation level, collation, row-lock, MVCC, and EXPLAIN cell without requiring a local database server

### Requirement: Install command and Hanami::Diagnostics
Under Hanami's CLI, `mankai-authz-sql` SHALL register `hanami authz install [--table=NAME]`, which writes the migration once into the app and prints the next migration step. `mankai-authz-sql.gemspec` SHALL also declare `spec.metadata["hanami_diagnostics"] = "lib/mankai/authz/sql/hanami_diagnostics.rb"` (Zeitwerk-ignored in `sql.rb`) and ship `Mankai::Authz::SQL::Diagnostics::MissingTables` matching missing `authz_tuples` (or custom table) `Sequel::DatabaseError` failures across SQLite, PostgreSQL, MySQL, and MariaDB with remediation hints (`hanami authz install` and `hanami db migrate`), verified by `spec/unit/mankai/authz/sql/diagnostics_spec.rb`.

#### Scenario: Install twice
- **WHEN** `hanami authz install` runs twice
- **THEN** one migration file exists and the second invocation reports the existing file

#### Scenario: Missing table diagnostic
- **WHEN** a `Sequel::DatabaseError` indicates the `authz_tuples` table does not exist on SQLite, PostgreSQL, MySQL, or MariaDB
- **THEN** `Mankai::Authz::SQL::Diagnostics::MissingTables` matches (`applies? == true`) and returns a title, explanation, and fix naming `hanami authz install` and `hanami db migrate`
