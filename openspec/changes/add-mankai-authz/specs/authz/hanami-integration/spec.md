# Spec Delta

## Purpose

Define how mankai-authz plugs into Hanami apps: the provider life cycle, the Engine for apps without Hanami, the action helper, Decision-based policies, the public SQL integration surface and the CLI.

## ADDED Requirements

### Requirement: Provider settings and validation
The provider SHALL expose the complete typed settings contract and reject invalid schema, store, refs, limits, bus and clock configuration before registration.

#### Scenario: Provider configuration contract
- **WHEN** the provider is configured and started
- **THEN** these defaults, accepted values and validation rules apply:
The gem SHALL register provider source `:authz` in group `:mankai_authz`. Its settings and defaults SHALL be:

| Setting | Default and accepted value |
|---|---|
| `schema` | Required; a `Mankai::Authz::Schema` |
| `store` | `:memory`; `:memory`, an object implementing the whole Store contract, or a factory responding to `call(container)` |
| `refs` | `{}`; a Hash of Module keys to schema namespace Strings or callables |
| `max_depth` | `8`; Integer in `1..32` |
| `max_tuples_per_check` | `10_000`; Integer in `100..1_000_000` |
| `max_tuples_per_lookup` | `100_000`; Integer in `1_000..10_000_000` |
| `max_lookup_results` | `1_000`; Integer in `1..100_000` |
| `max_lookup_candidates` | `2_000`; Integer in `100..1_000_000` |
| `max_write_size` | `1_000`; Integer in `1..100_000` |
| `delete_batch_size` | `1_000`; Integer in `1..100_000` |
| `expand_children_limit` | `100`; Integer in `1..10_000` |
| `notifications_key` | `"notifications"`; a non-empty String container key |
| `clock` | `-> { Time.now.utc }`; a callable returning a Time |

`start` MUST validate all settings before registering any component and MUST raise `ConfigurationError` naming the setting for a missing or wrong-type schema, an invalid refs map, a static refs namespace absent from the schema, an unknown store name, a nil or non-store object, a factory returning a nil or non-store object, a non-Integer or out-of-range limit, or an invalid notifications key or clock. A factory result is a store only when it implements every method in `authz/stores`' Store contract; the provider MUST NOT silently substitute a memory store. Callable refs are checked for callability at boot, and their returned `Ref` is checked when used as specified by `authz/references`.

#### Scenario: Missing or invalid schema
- **WHEN** the provider starts with no schema, nil, or an arbitrary class instead of a `Schema`
- **THEN** it raises `ConfigurationError` naming `schema` and registers none of the authz components

#### Scenario: Invalid refs
- **WHEN** refs is not a Hash, has a non-Module key or unsupported value, or maps a class to the absent namespace `"invoice"`
- **THEN** `ConfigurationError` naming `refs` is raised at boot before a store query

#### Scenario: Every numeric boundary
- **WHEN** each numeric setting is tested with a non-Integer, one below its range, both endpoints and one above its range
- **THEN** the invalid values raise `ConfigurationError` naming the setting and range, and both endpoints boot

#### Scenario: Factory result contract
- **WHEN** the store factory returns nil or an arbitrary object, or the configured store is nil or an unknown Symbol or String
- **THEN** `ConfigurationError` naming `store` is raised and no Engine is built over that value

#### Scenario: Valid factory
- **WHEN** a factory responds to `call(container)` and returns a valid store
- **THEN** that exact store is passed to the Engine and no fallback store is allocated

#### Scenario: Invalid bus or clock setting
- **WHEN** `notifications_key` is empty or not a String, or `clock` does not respond to `call`
- **THEN** `ConfigurationError` names the invalid setting before component registration

### Requirement: Cheap provider prepare, start, slices and stop
Provider `prepare` SHALL register events up front without touching any store or thread, `start` SHALL only wire and register components (retry-safe), `stop` SHALL release no app-owned or shared resources, and code changes SHALL require an app restart.

#### Scenario: Provider life-cycle contract
- **WHEN** a provider prepares, starts, or stops in an app or slice, or application code is reloaded
- **THEN** this registration, resource and restart contract applies:
`prepare` SHALL validate `notifications_key` and register the four `mankai.authz.*` events up front when the configured bus key exists in `target` (selecting `Instrumenter::NULL` when absent), performing zero store, DB, or thread work. `start` SHALL build only the configured store, `Refs`, `Limits`, instrumenter and `Engine` (retry-safe if a factory raises partway through); it MUST NOT query or inspect the store, test for tables, run migrations, start threads or spawn background work. It SHALL register relative keys `"engine"`, `"checker"`, `"writer"`, `"store"` and `"schema"`, yielding `"authz.engine"`, `"authz.checker"`, `"authz.writer"`, `"authz.store"` and `"authz.schema"` with `namespace: true`. The same provider MAY run in an app and in slices with independent configuration or with a slice sharing the app's store, and booting a subset of slices with `HANAMI_SLICES` MUST NOT require unloaded slices. `stop` SHALL be an explicit idempotent no-op returning nil: the provider owns no connection or thread, and in particular MUST NOT disconnect or close an app-owned SQL gateway or shared store or call `close` on the store.

Schema, refs, limits and store configuration are captured at provider boot. Code reloading MUST NOT mutate a running Engine; after editing those values the application must be restarted. Stopping and starting only the provider is not a code-reloading mechanism.

#### Scenario: Registered keys without storage work
- **WHEN** the provider prepares and starts around a spy store with `namespace: true`
- **THEN** `prepare` registers all four `mankai.authz.*` events when the bus is present, all five namespaced keys resolve after `start`, the Engine and its Checker and Writer agree on the same store and schema, no store method was called and the process thread set is unchanged

#### Scenario: Slice provider and partial slice loading
- **WHEN** app and slice containers register the provider with independent schemas/stores (or a slice shares the app's store), or the app boots with `HANAMI_SLICES=<slice>`
- **THEN** each loaded container resolves its own five components without overwriting another, stopping a slice sharing the app's store leaves the app's store open, and unloaded slices are not required

#### Scenario: Stop leaves app resources open
- **WHEN** a provider using a SQL store over an app-owned connection stops
- **THEN** `stop` returns nil, neither the store nor connection receives `close` or `disconnect`, and the app can continue using its gateway

#### Scenario: Schema edit under code reloading
- **WHEN** an app edits its schema or refs after boot
- **THEN** no watcher changes the existing Engine and the documentation requires a full app restart before the new values are used

### Requirement: Engine public contract
Engine SHALL be the validated, frozen wiring point for provider, Sandbox and plain Ruby use, with stable Checker and Writer readers.

#### Scenario: Engine construction contract
- **WHEN** an Engine is constructed with valid or invalid collaborators
- **THEN** this signature, validation and ownership contract applies:
`Mankai::Authz::Engine.new(schema:, store:, refs: {}, limits: Limits.new, instrumenter: Instrumenter::NULL, clock: -> { Time.now.utc })` SHALL be the one wiring point used by the provider, Sandbox and non-Hanami apps. It SHALL expose the same frozen `checker` and `writer` readers on every call and SHALL freeze the Engine itself without deep-freezing collaborators. Invalid schema, store, refs, limits, instrumenter or clock arguments MUST raise `ConfigurationError` before any store query; a store must implement the complete Store contract, an instrumenter must respond to `instrument`, and the clock must respond to `call`.

#### Scenario: Without Hanami
- **WHEN** a plain Ruby process builds an Engine with a valid schema and memory store
- **THEN** `engine.checker` returns a working Checker, `engine.writer` returns a working Writer, both readers return the same objects on repeated access and the Engine is frozen

#### Scenario: Two independent Engines
- **WHEN** two Engines use different stores and one writes a tuple
- **THEN** the other Engine cannot see it and neither Engine's limits or refs mutate the other's

#### Scenario: Invalid direct wiring
- **WHEN** an Engine is given a nil store, a partial store, a non-Limits limits value, an object that does not implement `instrument` or a non-callable clock, or an invalid schema or refs value
- **THEN** `ConfigurationError` is raised before any store call

### Requirement: Action helper inputs, returns and errors
`require_allowed!` SHALL accept a Decision and supported denial mapping, return or halt exactly as documented, and reject invalid inputs without manufacturing a response.

#### Scenario: Action helper contract
- **WHEN** an action passes an allowed, denied or invalid value to the helper
- **THEN** this argument, return, halt and exception contract applies:
`Mankai::Authz::Action#require_allowed!(decision, deny_as: :forbidden)` SHALL accept only a `Decision` and `:forbidden` or `:not_found`. It MUST validate `deny_as` even for an allowed decision, raise `ArgumentError` for another value or a non-Decision argument, return nil for an allowed Decision, and otherwise call protected `halt` with an implicit receiver and status 403 or 404 respectively. It MUST NOT put the decision reason in a response body and MUST NOT rescue the action's halt mechanism or an application exception.

#### Scenario: Allowed
- **WHEN** an allowed Decision is passed with either supported `deny_as`
- **THEN** the helper returns nil, does not halt and the action continues

#### Scenario: Forbidden and hidden resource
- **WHEN** denied Decisions are passed with the default and with `deny_as: :not_found`
- **THEN** the action halts with 403 and 404 respectively and neither response contains the denial reason

#### Scenario: Invalid arguments
- **WHEN** the helper receives `deny_as: "not_found"`, `deny_as: :unauthorized`, or nil instead of a Decision, including an allowed Decision with an invalid `deny_as`
- **THEN** it raises `ArgumentError` before calling `halt`

### Requirement: Policies are app-owned Decision components
Policies SHALL remain plain application components returning Decisions, with no gem registry, base class, fallback or exception conversion.

#### Scenario: Policy component contract
- **WHEN** an app policy computes a result or fails
- **THEN** this Decision, error and ownership contract applies:
The gem SHALL ship no policy base class, registry, name-based lookup or implicit invocation. An app policy is a plain container component whose methods accept app-owned subject and domain values, use an injected Checker when needed, and return `Decision.allow` or `Decision.deny(:reason)`. `Decision.allow` SHALL have nil reason; `Decision.deny(reason)` MUST raise `ArgumentError` unless reason is a Symbol. Policy exceptions and a policy returning the wrong type remain application errors; the gem MUST NOT convert them to an allow or a denial.

#### Scenario: Archived document
- **WHEN** an app policy returns `Decision.deny(:archived)` after the relationship check allows
- **THEN** `require_allowed!` handles that Decision exactly like a relationship denial

#### Scenario: Invalid policy result
- **WHEN** a policy returns nil or another object and the action passes it to `require_allowed!`
- **THEN** `ArgumentError` identifies the invalid Decision and no 403 or 404 is manufactured

#### Scenario: Invalid denial reason
- **WHEN** app code calls `Decision.deny("archived")` or `Decision.deny(nil)`
- **THEN** `ArgumentError` is raised

#### Scenario: Policy failure
- **WHEN** an app policy raises while reading archived state
- **THEN** that exception propagates unchanged and no policy name lookup or fallback Decision occurs

### Requirement: Wildcard objects remain invalid at integration edges
Engine, Checker, Writer and CLI SHALL follow `authz/references` wildcard rejection. In the CLI, ONLY `tuples --subject=<namespace>:*` MAY parse an explicit wildcard. Every other command or position, including `tuples --object`, MUST reject wildcards with `error: ` and exit 2. Sandbox fixtures MAY parse wildcards only as tuple subjects. Public grants MUST use `Ref.wildcard` with a `Tuple` or `writer.tuple`, never request parsing.

#### Scenario: Wildcard object rejected
- **WHEN** `writer.tuple(object: "document:*", relation: :viewer, subject: "user:alice")` or `hanami authz expand view document:*` is attempted
- **THEN** `InvalidRefError` is raised by the API, or the CLI prints an error and exits 2, and no tuple is read or written

#### Scenario: Explicit public grant
- **WHEN** developer code builds `Tuple.new(object: Ref.new("document", "2"), relation: "viewer", subject: Ref.wildcard("user"))`
- **THEN** the Writer accepts it when the schema declares `user:*`, while `Ref.parse("user:*")` remains invalid

### Requirement: SQL public integration surface
The SQL gem SHALL publish a small explicit Store, factory and Migration API for Hanami and plain Sequel integrations; all other implementation remains private.

#### Scenario: SQL API surface contract
- **WHEN** SQL gem API annotations and integration examples are audited
- **THEN** exactly this public and private surface applies:
The SQL gem's public API SHALL consist only of `Mankai::Authz::SQL` and `.store(gateway: "db.gateway", table: :authz_tuples, logger_key: "logger")`, `SQL::Store.new(db:, table: :authz_tuples)` plus the Store contract methods, and `SQL::Migration.render(table: :authz_tuples, migration_dsl: "ROM::SQL")`, `.install(root:, out: $stdout, table: :authz_tuples, now: Time.now.utc)` and `.apply(db, direction = :up, table: :authz_tuples)`, together with the SQL gem version and inherited public errors and value objects. `SQL.database`, row conversion, CLI classes, `Diagnostics::MissingTables` (`hanami_diagnostics.rb`), and template internals SHALL be private API. `table:` on the Store accepts a Symbol or qualified Sequel identifier; the migration accepts its validated table name. This list is normative for the SQL gem's YARD annotations and README.

#### Scenario: Plain Sequel integration
- **WHEN** a non-Hanami app applies `SQL::Migration.apply`, constructs `SQL::Store.new(db:)`, and passes it to `Engine.new`
- **THEN** checks and writes work without loading Hanami or the CLI

#### Scenario: Provider factory integration
- **WHEN** provider configuration uses `SQL.store(gateway: "db.gateway", table: :authz_tuples)`
- **THEN** provider start resolves that gateway to a `Sequel::Database`, constructs the Store with the chosen table and returns it as the Engine's store

#### Scenario: Public API annotation audit
- **WHEN** the SQL gem's API documentation is inspected
- **THEN** exactly the listed module, factory, Store, Migration methods and version are public, and database resolution, rows, diagnostics, and CLI implementation are marked private

### Requirement: CLI discovery and load order
Core and SQL SHALL discover their commands through direct Hanami CLI registration under one prefix, without a mutable installer registry or runtime CLI loading.

#### Scenario: CLI loading contract
- **WHEN** gems load with or without Hanami CLI and with either gem require order
- **THEN** this registration, discovery and core-only contract applies:
The core entry point SHALL require its ignored `cli.rb` only when `Hanami::CLI::Commands::App::Command` is already defined. That file SHALL directly register `check`, `expand`, `tuples`, `doctor`, `verify` and `cleanup` under `Hanami::CLI.register "authz"`; it MUST NOT define `CLI.installers`, another mutable installer registry, or refer to the SQL gem. The SQL gem SHALL require the core gem, then require its own ignored `sql/cli.rb` under the same Hanami CLI condition and directly register `install` under the same `authz` prefix. Thus core-before-SQL and an external request to load SQL-before-core both result in core registration followed by SQL registration. Ordinary web/runtime requires MUST NOT load either CLI file. CLI commands SHALL use a stream helper supporting both Hanami 3.0 (`out`/`err`) and 3.1 (`stdout`/`stderr`).

With only mankai-authz in the `:cli` group, the six core commands exist and `authz install` is an unknown command, not a successful no-op. With both gems in `[:default, :cli]`, all seven commands exist. Requiring a gem twice MUST NOT duplicate registrations.

#### Scenario: Core-only discovery
- **WHEN** a subprocess runs the real `hanami` executable in a fixture app with only mankai-authz in its CLI bundle
- **THEN** `hanami authz --help` lists exactly the six core commands, and `hanami authz install` writes Hanami's unknown-command diagnostic to stderr and exits nonzero

#### Scenario: Core and SQL discovery
- **WHEN** subprocesses run the real `hanami authz --help` with both gems in the CLI bundle, once requiring core first and once requiring SQL first
- **THEN** both runs list `check`, `expand`, `tuples`, `doctor`, `verify`, `cleanup` and `install` once each

#### Scenario: Runtime require
- **WHEN** a child process without Hanami CLI requires `mankai/authz` and then `mankai/authz/sql`
- **THEN** neither CLI implementation is loaded and no command registry is created

### Requirement: CLI syntax and option applicability
Every authz command SHALL accept only its documented arguments and options, with explicit provider, slice, table, numeric and format rules.

#### Scenario: Command syntax contract
- **WHEN** an operator invokes any authz command
- **THEN** these forms, component selections and option-validation rules apply:
The exact command forms SHALL be:

```text
hanami authz check SUBJECT PERMISSION OBJECT [--provider=NAME] [--slice=NAME]
hanami authz expand PERMISSION OBJECT [--format=text|json] [--provider=NAME] [--slice=NAME]
hanami authz tuples [--namespace=NAMESPACE] [--object=REF] [--subject=REF_OR_SUBJECT_SET]
                    [--relation=RELATION] [--limit=INTEGER] [--all] [--format=text|jsonl]
                    [--provider=NAME] [--slice=NAME]
hanami authz doctor [--provider=NAME] [--slice=NAME]
hanami authz verify [--fix] [--limit=INTEGER] [--provider=NAME] [--slice=NAME]
hanami authz cleanup [--limit=INTEGER] [--provider=NAME] [--slice=NAME]
hanami authz install [--table=NAME]
```

`--provider` defaults to `authz` and selects the provider prefix in the selected app or slice container. `--slice` selects `app.slices[name.to_sym]`; without it the command selects `app`. Only the selected provider is started, and only its required components are resolved: Checker for check and expand, Store for tuples, Store and Schema for doctor, Store and Schema plus Writer only for `verify --fix`, and Writer for cleanup. These six commands reject `--table`. SQL `install` operates on `app.root`, never starts a provider or connects to a database, defaults `--table` to `authz_tuples`, and rejects `--provider` and `--slice`.

`--limit` is a base-10 Integer: `1..100_000` for tuples (default 100 and also the page size with `--all`) and verify (default 1_000), and `1..100_000` for cleanup (default 10_000, deleted in batches of at most 1_000). `--format` accepts only the values shown for that command. `--all` means page until `next_cursor` is nil, not ignore safety validation. Unknown options, missing required arguments, options on the wrong command and unsupported format or option combinations are input errors with status 2.

#### Scenario: Provider and slice selection
- **WHEN** `check --provider=sharing --slice=admin` runs
- **THEN** only `sharing` is started in the admin slice and `sharing.checker` is used, while the app's default `authz` provider is not started

#### Scenario: Numeric options fail before boot
- **WHEN** any numeric option is `0`, negative, empty, `1.5`, `12x`, or above 100_000
- **THEN** that command prints one `error: ` line to stderr and explicitly exits 2 without loading the app, starting a provider or touching a database

#### Scenario: Unsupported format or combination
- **WHEN** `expand --format=jsonl`, `tuples --format=json`, `tuples --all=false`, `install --provider=authz`, or a core command with `--table=x` is invoked
- **THEN** the command prints one `error: ` line to stderr and exits 2 without performing its operation

#### Scenario: Install does not boot the app
- **WHEN** `hanami authz install --table=sharing_tuples` runs
- **THEN** it uses only `app.root` and the SQL Migration installer, with no provider start, component lookup, SQL connection or migration execution

### Requirement: CLI reference handling and successful output
Commands SHALL enforce the wildcard boundary and produce exact successful stdout and explicit domain exit statuses.

#### Scenario: Successful command contract
- **WHEN** any command completes normally or reports an expected domain finding
- **THEN** this parsing, output and status contract applies:
Reference arguments for check and expand, and the object filter for tuples, MUST be parsed with `allow_wildcard: false`. ONLY the tuples subject filter MAY parse an explicit wildcard with `allow_wildcard: true`; a SubjectSet there remains subject to ordinary reference validation. Any wildcard in any other CLI command or position is an input error with status 2. Success output goes to stdout, diagnostics go to stderr, and every command's `call` path explicitly exits after printing:

| Command | Successful result and stdout | Exit |
|---|---|---|
| `check` | `allowed` or `denied (<reason>)`, one line | 0 allowed; 1 denied |
| `expand` | Two-space-indented text tree by default; `JSON.pretty_generate(tree.to_h)` for JSON | 0 |
| `tuples` | One tuple text per line, appending ` expires=<ISO8601 UTC>` when present; JSONL has exactly `tuple` and `expires_at` keys, with null expiry when permanent | 0, including no matches |
| `doctor` | `namespace`, `relation`, `live`, `expired` table, then `unknown:` findings and the empty-table backfill hint when applicable | 0 healthy; 1 empty whole table or unknown tuples |
| `verify` | For each invalid reason, `<reason>: <count>` and at most 10 example tuples; with `--fix`, also `deleted <n>` | 0 no invalid tuples; 1 whenever invalid tuples were found, including after fixing |
| `cleanup` | `deleted <n>` | 0, including zero |
| `install` | The migration path and `Run \`hanami db migrate\` to create the table.`; an existing migration is reported rather than replaced | 0 on first and repeated install |

A relation with zero tuples is doctor information, not a failure; a completely empty table prints `empty table: run your backfill (see README, Life cycle)` and exits 1. `verify --fix` MUST delete only the invalid tuples it found through Writer batches and still exits 1 for that run; a later clean verify prints no invalid findings, prints `deleted 0` only when `--fix` was supplied, and exits 0. `tuples --all` prints every match in store page order without duplicates.

#### Scenario: Check denied
- **WHEN** `hanami authz check user:bob edit document:1` is denied for `:no_path`
- **THEN** stdout is exactly `denied (no_path)` plus a newline, stderr is empty and the command explicitly exits 1

#### Scenario: Only the tuples subject filter accepts a wildcard
- **WHEN** `tuples --subject=user:*` runs, and separately `tuples --object=document:*`, `check user:* view document:1`, `check user:alice view document:*` or `expand view document:*` runs
- **THEN** only the first exports matching public-grant rows with status 0; every other invocation prints one `error: ` line to stderr and explicitly exits 2 without reading or writing tuples

#### Scenario: Export all
- **WHEN** `hanami authz tuples --all --limit=2 --format=jsonl` has five matches
- **THEN** three pages are read internally, exactly five JSON objects appear on stdout in page order with exact key sets, and the command exits 0

#### Scenario: Empty relation versus empty table
- **WHEN** doctor finds a live tuple but the declared `banned` relation is empty, and later runs against a completely empty table
- **THEN** the first reports zero for `banned` and exits 0, while the second prints the backfill hint and exits 1

#### Scenario: Verify read-only, fix and rerun
- **WHEN** invalid tuples exist and verify runs without `--fix`, then with `--fix`, then again with `--fix`
- **THEN** the first groups findings, deletes nothing and exits 1; the second deletes only those tuples and exits 1; the third prints `deleted 0` and exits 0

#### Scenario: Cleanup totals
- **WHEN** cleanup has no expired tuples, and later has 1_500 with its default limit
- **THEN** the runs print `deleted 0` and `deleted 1500`, respectively, use batches no larger than 1_000 and exit 0

#### Scenario: Install twice
- **WHEN** `hanami authz install` runs twice in the same app
- **THEN** both runs exit 0, one migration file exists, the second run leaves its bytes untouched, and both stdout messages include the migration path and migration next step

### Requirement: CLI exception and exit-status matrix
Every command branch SHALL explicitly exit 0, 1 or 2 according to one complete input, domain and operational exception matrix.

#### Scenario: Exception classification contract
- **WHEN** a command succeeds, finds a domain issue or raises an expected exception
- **THEN** this stream, message and status matrix applies:
Every authz command, including install and every success or error branch, SHALL end its `call` path with an explicit `exit(0)`, `exit(1)` or `exit(2)`. Expected input and configuration failures print one newline-normalized stderr line beginning `error: `, produce no success output or backtrace, and exit 2. Domain findings use stdout and exit 1 as defined above. Operational failures print one `error: ` line to stderr and exit 1. The matrix is:

| Condition | Exit and handling |
|---|---|
| Missing required argument, unknown or inapplicable option, malformed or out-of-range numeric option, unsupported format or combination | 2; validate before app/provider work where possible |
| `InvalidRefError`, `UnknownNamespaceError`, `UnknownPermissionError`, wildcard in a forbidden position | 2; no write or delete |
| Missing named provider, provider start failure caused by `ConfigurationError`, or missing required component key | 2; identify the provider or component without trying another provider or store |
| `Hanami::AppLoadError` or `Hanami::SliceLoadError`, including an unknown slice | 2; no fallback to the app container |
| Any other `ConfigurationError`, including invalid install table or an over-long derived index name | 2 |
| Database/driver error raised by a Store or Writer | 1; no conversion to denied, healthy, verified or deleted zero |
| Filesystem, permission, rendering or other installer error after table validation | 1; no success or idempotence message |
| Another `StandardError` not classified above | 1 at the command boundary, with its class and one-line message; `SystemExit`, `Interrupt` and other non-StandardError exceptions are not swallowed |

The core CLI MUST achieve this classification without requiring Sequel or referring to SQL constants. Expected write `Failure` values are not exceptions: verify reports them as operational failures with status 1 and does not claim a fix succeeded.

#### Scenario: Missing provider or component
- **WHEN** `--provider=nope` is not registered, or the selected provider starts but its required `"nope.writer"` key is absent
- **THEN** the command prints one `error: ` line naming the provider or component and exits 2 without trying `authz` or a memory store

#### Scenario: App and slice load failures
- **WHEN** `app` raises `Hanami::AppLoadError`, and separately `app.slices[:nope]` raises `Hanami::SliceLoadError`
- **THEN** both print one `error: ` line to stderr and exit 2, with no fallback container

#### Scenario: Database failure is not a domain result
- **WHEN** check, doctor, verify, tuples or cleanup receives a database error from its store
- **THEN** each exits 1, prints one operational `error: ` line to stderr and does not print `denied`, a healthy table, a verification success or `deleted 0`

#### Scenario: Invalid table versus installer failure
- **WHEN** install receives `Bad-Table`, and separately its valid migration write raises a filesystem error
- **THEN** the invalid table exits 2 before writing, while the filesystem failure exits 1; neither prints a migration success message

#### Scenario: Explicit status on every command
- **WHEN** command specs invoke each success, domain-finding and error branch
- **THEN** each raises `SystemExit` with the matrix's status rather than relying on Hanami to exit after `call` returns

### Requirement: Real CLI smoke coverage
CLI integration coverage SHALL include subprocess smoke tests through the installed `hanami` executable and Bundler-loaded gem entry points, not only direct `Command#call` instantiation. Direct command specs MAY stub `app` for the complete matrix, but the smoke tests MUST prove command discovery, argument parsing, provider boot, stdout, stderr and process exit status together.

#### Scenario: End-to-end command smoke
- **WHEN** the suite runs real `hanami authz check` for allowed and denied fixtures, `tuples --limit=bad`, and SQL `install` twice in a temporary fixture app
- **THEN** it observes process statuses 0, 1, 2, 0 and 0 respectively, the specified streams and output, and one installed migration

### Requirement: Persisted-row errors remain storage-specific
The common CLI contract applies to values returned through the Store contract. Raw persisted rows that violate a backend's representation or integrity assumptions SHALL be handled as specified by that backend's storage specs; the shared CLI suite MUST NOT invent one portable conversion or exception result for such corruption.

#### Scenario: Malformed persisted row
- **WHEN** a test inserts a raw row that cannot represent a valid `Tuple`
- **THEN** the relevant memory or SQL storage spec defines the conversion or error behavior, and the shared CLI scenarios do not require unrelated stores to reproduce it
