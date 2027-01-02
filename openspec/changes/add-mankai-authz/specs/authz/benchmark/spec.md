# Spec Delta

## Purpose

Define a repeatable, correctness-checked benchmark for the SQL store so later scale work is chosen from measured numbers rather than estimates. Timings are comparative data, never a performance gate.

## ADDED Requirements

### Requirement: Deterministic data set and environment overrides
The generator SHALL reproduce its Tuples and scenario catalog from explicit settings and support a tiny end-to-end run through environment overrides.

#### Scenario: Generator contract
- **WHEN** data is generated with default, overridden, repeated or invalid settings
- **THEN** this deterministic data-shape and validation contract applies:
`bench/data.rb` SHALL use a local `Random` instance seeded from `AUTHZ_BENCH_SEED` (default `12345`), deterministic id formats and stable iteration order; it MUST NOT call global `srand` or depend on hash randomization, wall-clock time, database row ids or process id. It builds the reference schema data through `Writer#write_each` and returns a catalog naming the exact objects and expected outcomes used by every scenario.

The defaults and their positive-Integer environment overrides are:

| Setting | Environment variable | Default data shape |
|---|---|---|
| users | `AUTHZ_BENCH_USERS` | 10_000 |
| groups | `AUTHZ_BENCH_GROUPS` | 500 |
| group depth | `AUTHZ_BENCH_GROUP_DEPTH` | 3 |
| memberships per group | `AUTHZ_BENCH_GROUP_MEMBERS` | 50 |
| folders | `AUTHZ_BENCH_FOLDERS` | 2_000 |
| folder depth | `AUTHZ_BENCH_FOLDER_DEPTH` | 6 |
| documents | `AUTHZ_BENCH_DOCUMENTS` | 100_000 |
| seed | `AUTHZ_BENCH_SEED` | 12345 |

Every document has exactly one owner and one parent folder and receives up to three editor or viewer grants, including group grants. Deterministically selected documents make 10% public through explicit `Ref.wildcard("user")` Tuple values and 1% banned; for a nonzero tiny data set, each selected class has at least one document so every code path remains testable. Group nesting reaches the configured depth, folders form parent trees of the configured depth, and generated ids sort in their generation order. Percentage selection, grant choice and scenario choice all derive from the local seed and settings.

Invalid, zero or negative numeric overrides MUST fail with a clear message before opening or migrating a database. Empty `DATABASE_URL` counts as unset.

#### Scenario: Same data twice
- **WHEN** the generator runs twice with identical environment settings
- **THEN** the sorted arrays of `[Tuple#key, expires_at]` and the scenario catalog are identical, including write order and public wildcard value objects

#### Scenario: Different seed
- **WHEN** only `AUTHZ_BENCH_SEED` changes
- **THEN** sizes and id formats remain stable while at least one grant assignment or scenario catalog entry changes

#### Scenario: Tiny end-to-end run
- **WHEN** the benchmark subprocess uses users 20, groups 6, group depth 3, group members 3, folders 12, folder depth 2, documents 40, warmup 1 and measured iterations 2 through the documented environment variables
- **THEN** it exercises every scenario, including at least one public and one banned document, finishes without a large default data set, and its correctness checks pass

#### Scenario: Invalid size
- **WHEN** `AUTHZ_BENCH_DOCUMENTS=0` or `AUTHZ_BENCH_USERS=many` is supplied
- **THEN** generation reports the offending variable and no database is opened or migrated

### Requirement: Correctness before timing
Every scenario SHALL pass independent public-API correctness checks before warmup or measurement, with no timing report after a correctness failure.

#### Scenario: Preflight correctness contract
- **WHEN** the benchmark prepares its scenario catalog
- **THEN** it proves all of the following before recording a sample:
Before any warmup or measured iteration, `bench/run.rb` SHALL assert the scenario catalog against the real public API. A correctness failure MUST exit nonzero, identify the scenario and print no timing table that could be mistaken for valid results. At minimum it asserts:

- direct owner, nested-group and folder-inheritance checks are allowed; no-path and banned checks are denied with the expected reason;
- `check_many` returns exactly the 50 requested unique Ref keys (or the configured tiny-set size), in input order, with each Decision equal to an independent single `check`;
- both lookups return the independently computed allowed id set for their page in byte order, and every returned id independently checks as allowed without reusing lookup's memo or snapshot;
- both lookups have the catalog's exact id count, `complete` Boolean and `next_after` value, and a follow-up `after: next_after` has no duplicates or gaps when a cursor is present;
- expand has the expected root object and permission and contains the catalog's inheritance path;
- one-tuple and 500-tuple writes return `WriteResult(inserted: 1, deleted: 0)` and `WriteResult(inserted: 500, deleted: 0)`; immediately repeating them returns the same counts and leaves exactly one stored Tuple per unique key.

Tiny mode MAY use proportionally smaller check_many and write-batch fixture sizes, which must be printed, but it MUST retain both the single and batch cases and all correctness assertions.

#### Scenario: Decision mismatch stops the run
- **WHEN** the nested-group catalog expects allowed but Checker returns denied
- **THEN** the benchmark stops before warmup, names that scenario and emits no median or percentile table

#### Scenario: Independent lookup agreement
- **WHEN** the public-document lookup is validated
- **THEN** its ids equal an independently calculated expected page, every id passes a fresh Checker call, and its exact count, completeness and cursor equal the catalog

#### Scenario: Cursor agreement
- **WHEN** a validated lookup has a non-nil `next_after`
- **THEN** the follow-up page begins after that exact id and the concatenated pages contain no duplicate or missing expected ids

#### Scenario: Idempotent write rerun
- **WHEN** the one-tuple and batch writes each run twice before timing
- **THEN** both runs report input-based inserted counts, no delete count changes, and an independent read finds one row per Tuple key rather than duplicates

### Requirement: Warmup, measurement and statistics
Each scenario SHALL use configurable warmup and measured iterations, a monotonic clock and explicitly defined median and p95 calculations.

#### Scenario: Measurement and statistics contract
- **WHEN** samples are collected and summarized
- **THEN** these iteration, clock and statistic rules apply:
Each scenario SHALL run `AUTHZ_BENCH_WARMUP` iterations (default 3) followed by `AUTHZ_BENCH_ITERATIONS` measured iterations (default 20); both overrides accept Integers of at least 1 and are validated before database setup. Setup, migration, generation, correctness assertions and warmups are excluded from measured timings and query counts. Each measured call uses `Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_second)` immediately before and after the complete public API call, and reports milliseconds.

For measured durations, median is the middle sorted value for an odd count and the arithmetic mean of the two middle values for an even count. The 95th percentile uses the nearest-rank method: sort the samples ascending and select element `ceil(0.95 * n)` using one-based rank, with no interpolation. Query-count median uses the same median rule. The report prints warmup and measured counts and all raw scenario sample counts.

#### Scenario: Even median and nearest-rank percentile
- **WHEN** a statistics unit test supplies 20 known, unsorted durations
- **THEN** median averages sorted positions 10 and 11 and p95 selects sorted position 19, not an interpolated or rounded alternative

#### Scenario: Monotonic timing boundary
- **WHEN** a scenario is measured
- **THEN** the clock is monotonic, the measured interval includes argument validation, snapshots and all store work, and excludes setup, correctness and warmup work

#### Scenario: Iteration overrides
- **WHEN** warmup is 1 and measured iterations is 2
- **THEN** each scenario executes exactly one unmeasured warmup and two measured samples, and the report states those counts

### Requirement: Query logging and write measurement
Measured query counts and durations SHALL include the complete public operation and all SQL, while setup and warmup remain excluded.

#### Scenario: Query and write accounting contract
- **WHEN** a read or write scenario is measured
- **THEN** this logging, transaction and write-fixture contract applies:
A Sequel query logger SHALL count every SQL statement emitted during each measured call, including SELECT, INSERT, UPDATE, DELETE and transaction BEGIN, COMMIT or ROLLBACK statements. Logger installation, migration, data generation, correctness checks and warmup statements are excluded. Query logging remains enabled for every measured scenario, so its overhead is included consistently. The benchmark MUST NOT infer query counts from method calls or silently omit transaction statements.

The write scenarios measure the entire Writer operation, including validation, deletes-first ordering, upsert, transaction statements and event publication. They repeatedly upsert deterministic one-tuple and 500-tuple fixtures so measured data does not grow between iterations; their reported inserted values remain input counts, not database affected-row counts. Any cleanup needed between scenarios occurs outside measured regions and is reported as setup, never hidden inside a timed sample.

#### Scenario: Read query count includes a snapshot
- **WHEN** a check emits BEGIN, two SELECT statements and COMMIT in a measured iteration
- **THEN** its query sample is 4, while generation and warmup statements add nothing to that sample

#### Scenario: Write query count includes writes and transaction
- **WHEN** a batch write emits transaction statements and SQL upserts in a measured iteration
- **THEN** all of those statements contribute to its query sample and its timing includes the full Writer call

#### Scenario: Stable write data shape
- **WHEN** warmup and all measured write iterations finish
- **THEN** the deterministic write fixtures still have one row per key and the next scenario sees the same documented base data shape

### Requirement: Benchmark report and environment metadata
The benchmark SHALL print all scenarios, measurements and reproducibility metadata without credentials, and MUST NOT gate on comparative numbers.

#### Scenario: Report contract
- **WHEN** `make bench/authz` runs on SQLite or another configured database
- **THEN** this report, environment and exit-status contract applies:
`bench/run.rb` SHALL use `DATABASE_URL`, defaulting to a temporary SQLite file that is removed afterwards, and MUST NOT start a database server or container. `make bench/authz` runs it and is not a dependency of `make test/all`. The report includes one row for direct owner, nested-group, configured-depth folder, denied, banned, `check_many`, typical-user lookup, all-public-user lookup, expand, one-tuple write and 500-tuple write scenarios. Each row prints scenario, sample count, median ms, nearest-rank p95 ms and median query count.

Before the table, the report SHALL print the seed and all sizes, warmup and measured counts, Ruby description, both authz gem versions, Sequel and adapter versions, database adapter and server version, and connection-relevant settings. For SQLite this includes the SQLite library version and `journal_mode`, `synchronous`, `busy_timeout` and `foreign_keys` PRAGMA values. For other databases it includes the server version and adapter/session settings that affect isolation or fractional seconds. Passwords and credentials in `DATABASE_URL` MUST NOT be printed.

The report is for comparison between versions and environments, with no absolute latency or query-count thresholds. Setup time and generated tuple counts MAY be printed separately but MUST be labelled as excluded. A successful run exits 0 regardless of whether numbers improved or regressed; invalid data, correctness failures and operational errors still fail.

#### Scenario: Default table
- **WHEN** `make bench/authz` runs without `DATABASE_URL`
- **THEN** it uses a temporary SQLite file and prints every documented metadata field and all eleven scenario rows with the three measurements

#### Scenario: Comparative non-gate
- **WHEN** two correct runs have different timings or query counts
- **THEN** neither comparison changes the exit status, and the output describes the figures as comparative rather than promises or thresholds

#### Scenario: Credential redaction
- **WHEN** `DATABASE_URL` contains a username and password
- **THEN** adapter metadata is printed without the password or full URL

#### Scenario: Test suite exclusion
- **WHEN** `make test/all` runs
- **THEN** neither benchmark generation nor benchmark measurement runs
