# Spec Delta

## Purpose

Define what the gems, repository documentation and demo app must teach, including safe adoption with existing data, rollout, schema evolution, multi-tenancy, caching and the checks required for delivery.

## ADDED Requirements

### Requirement: Core README contents
The core README SHALL provide complete installation, API, integration, operation and CLI reference material.

#### Scenario: Core reference contract
- **WHEN** a developer installs, configures or operates the gem from its README
- **THEN** all of the following topics and integration details are present:
The core README SHALL cover: what relationship-based authorization is; a globally-unique-ids callout before Install; install and provider settings with every default and range; the schema language and cycle rules; references and `refs`; writing tuples with the rollback pattern and `delete_all`; `require_allowed!` and 403 versus 404; listing with paging; debugging; policies; expiry cleanup; limits and cost; consistency and snapshot transaction cost; slices; provider stop and restart semantics; testing; use without Hanami; writing a store; events and their id-free payloads; and the complete CLI syntax and statuses.

The provider section MUST require both gem entry points when SQL is used and both `[:default, :cli]` groups when CLI installation is wanted. It MUST explain that schema, refs, limits and store changes require an app restart, that provider stop does not close the app's SQL connection, and that `authz.store` is for storage integration and reads while applications write through `authz.writer`.

#### Scenario: Unique ids callout
- **WHEN** a reader opens the README
- **THEN** the unique-ids requirement, what satisfies it and the fix for per-tenant or reused ids appear before Install

#### Scenario: Provider reference
- **WHEN** a reader copies the SQL provider configuration
- **THEN** it contains both requires and CLI groups, every setting default and range, the five registered keys, and the stop and restart rules

#### Scenario: CLI reference
- **WHEN** a reader needs an export, cleanup or installation command
- **THEN** the README gives the exact options, applicable provider or slice, output stream, exit status and core-only install behavior rather than an incomplete example

### Requirement: Repository documentation beyond READMEs
Authorization SHALL be integrated throughout the repository's installation, guide, reference, explanation, navigation, compatibility and contributor documentation.

#### Scenario: Repository documentation contract
- **WHEN** the documentation site and contributor entry points are updated
- **THEN** all of these source files and build rules are covered:
The change SHALL integrate authorization into the existing documentation set, not stop at gem READMEs:

- root `README.md`, `docs/index.md` and the Zensical site description list authorization and both new gems;
- `docs/get-started/installation.md` adds the gem groups, `hanami authz install`, migration and provider steps;
- `docs/reference/authz/index.md` and `docs/reference/authz-sql/index.md` include their respective gem READMEs with `pymdownx.snippets`;
- task guides under `docs/guides/authz/` cover checks and policies, SQL operation, adoption and life cycle, caching and testing, with links from `docs/guides/index.md`;
- `docs/explanation/authz.md` explains tuples, schema evaluation, wildcards, globally unique ids, snapshots, denial on limits, and lookup completeness, with a link from the concepts material;
- `zensical.toml` adds the guides, explanation and both reference pages to navigation;
- `docs/reference/compatibility.md` changes the totals to eleven gems and five SQL gems, documents Hanami 3 provider and CLI support, and includes mankai-authz-sql in the tested database matrix without changing the established version-support rules;
- `AGENTS.md`, `CONTRIBUTING.md` and `docs/contributing/development.md` update gem counts, root-bundle and worktree conventions, `test/authz`, `test/authz-sql`, five-gem `test/sql-all` (plus `test/hardening-sql`) and matrix coverage, `bench/authz`, demo migration requirements and docs inputs.

README links included by reference pages MUST be absolute URLs or resolve from the including page. `make docs/build` (strict mode) MUST pass with the new snippets and navigation.

#### Scenario: Reference pages use source READMEs
- **WHEN** a reader opens either authorization reference page in the built site
- **THEN** its content comes from the gem README and its links resolve, with no duplicated stale README body

#### Scenario: Contributor discovers commands
- **WHEN** a contributor reads AGENTS or the development guide
- **THEN** it finds both new test targets, the five-SQL-gem matrix (plus `test/hardening-sql`), the non-gating benchmark and the owner/CI demo migration requirement

#### Scenario: Strict documentation build
- **WHEN** `make docs/build` runs after all documentation edits
- **THEN** Zensical builds every new navigation target, included README and cross-link without warnings or errors

### Requirement: Adoption and shadow life cycle
The Life cycle chapter SHALL guide an existing app from empty table through dual-write, backfill, verification and app-owned shadow mode to enforcement.

#### Scenario: Adoption guide contract
- **WHEN** an app follows the adoption and rollout guide
- **THEN** it receives these ordered steps, examples and coverage warnings:
The core README SHALL have a Life cycle chapter with executable-shaped code samples for install, schema and refs, same-transaction dual writes, an app backfill operation using `write_each`, `doctor` and `verify`, shadow rollout, enforcement, schema changes, reconciliation, removal and operation. Shadow mode is an app policy pattern, not a gem setting: while `authz_enforce` is false the policy computes both answers, returns the existing rule's Decision and reports disagreements through app-owned diagnostics. The gem's Checker always returns its real answer.

The adoption guide MUST NOT present `doctor` as proof of complete domain coverage: it detects an empty table, empty relations and unknown tuples, while the app must compare expected domain records with backfill results before enforcement.

#### Scenario: Empty table after install
- **WHEN** an app with years of existing ownership data installs the gem
- **THEN** the guide orders dual-write, backfill, domain coverage checks, doctor, verify and shadow before enforcement, and doctor flags the initially empty table

#### Scenario: Shadow disagreement
- **WHEN** `authz_enforce` is false and the existing rule allows while `authz.check` denies
- **THEN** the documented policy returns the existing allow and reports the disagreement without a gem shadow mode or altered Checker result

#### Scenario: Partially backfilled table
- **WHEN** one thousand domain objects exist but only ten have tuples
- **THEN** the guide requires an app-specific coverage reconciliation even though doctor no longer reports an empty table

### Requirement: Backfill and reconciliation cannot resurrect stale grants
Backfill and reconciliation guides SHALL distinguish idempotent reruns from concurrency safety and require snapshot, locking or version checks plus a final drift gate.

#### Scenario: Concurrent reconciliation contract
- **WHEN** historical writes or reconciliation overlap live domain changes
- **THEN** the documentation requires all of these safeguards:
The adoption and reconciliation recipes MUST state that upsert makes `write_each` idempotent under reruns, not concurrency-safe. A backfill page read before a concurrent revocation can otherwise write the old grant afterwards; an upsert cannot detect that the source row changed, and a reconciliation delete can just as easily remove a newer tuple.

The documented safe procedure SHALL:

1. enable same-transaction dual writes before reading historical data;
2. page from a consistent domain snapshot and record source versions or updated-at values;
3. lock source rows or use an app-owned namespace write lock when applying a reconciliation difference, and run backfills outside request transactions;
4. prevent old backfill workers from continuing after their generation is superseded;
5. before enforcement or destructive reconciliation, exclude domain writers briefly or take the same app lock, recompute both expected and actual differences from fresh reads, apply the final difference, and run the final drift check; and
6. keep enforcement disabled until every backfill worker has finished and that final check passes.

An app that cannot lock or pause writers MUST use version-checked app writes and repeat reconciliation until no drift remains; it MUST NOT rely on upsert ordering alone. No stale backfill or reconciliation pass may be allowed to recreate a grant revoked after its snapshot.

#### Scenario: Revocation races a historical page
- **WHEN** a backfill page captured alice as viewer, a dual-write transaction revokes her, and the old page is then applied
- **THEN** the guide explains that an unguarded upsert would resurrect the grant and requires the lock or version check plus final drift pass to remove it before enforcement

#### Scenario: New grant races reconciliation delete
- **WHEN** reconciliation computed a delete just before a new same-transaction grant commits
- **THEN** the documented final locked reread prevents the stale difference from deleting that new grant

#### Scenario: Idempotent rerun after failure
- **WHEN** the same backfill input is rerun after fixing an invalid batch with no concurrent domain changes
- **THEN** upserts leave one Tuple per key and the guide distinguishes this safety from concurrency safety

### Requirement: Three-deploy relation rename with deterministic merge
The rename recipe SHALL preserve dual-read and dual-write compatibility, retire old writers before removal and deterministically merge duplicate keys and expiries.

#### Scenario: Compatible rename contract
- **WHEN** an app renames a relation used by object relations or subject sets
- **THEN** the guide mandates this rollout and merge behavior:
The Life cycle chapter's relation-rename recipe SHALL use this rollout, covering both `Tuple#relation` and subject-set `subject_relation` where the renamed relation is used:

1. Deploy a schema declaring old and new names with permissions reading both (`any(:old, :new)`), and deploy writers that write both names atomically. Old application instances can continue writing only the old name during the rolling deploy because all readers accept both.
2. Backfill new-name Tuples from old-name Tuples through the Writer. After every old-only writer is retired, deploy new-only writers while readers still accept both, then run shadow comparisons and the locked final drift check.
3. Only after those checks pass, deploy the schema without the old name so old tuples become inert. Run read-only verification before removal, run `verify --fix` only when no writer can recreate old rows, then run a final verify and remove obsolete compatibility code.

When old and new forms map to the same new `Tuple#key`, the recipe MUST deduplicate deterministically before `write_each`: sort canonical tuples by key, emit exactly one Tuple per key, merge expiries toward the later instant, and treat nil expiry (permanent) as later than every Time. Input enumeration order MUST NOT decide the surviving expiry. The recipe uses public value objects and Writer calls, not an unvalidated textual or direct-table rewrite.

#### Scenario: Both names during rolling deploy
- **WHEN** an old instance writes only `viewer` while a new instance writes both `viewer` and `reader`
- **THEN** the dual-read schema gives the same permission result from either form and no old writer must be stopped before the compatible schema is live

#### Scenario: Duplicate merge chooses permanent
- **WHEN** old and new forms of the same canonical Tuple have an expiry and nil expiry
- **THEN** the backfilled new Tuple is permanent and appears once, regardless of which source was enumerated first

#### Scenario: Duplicate merge chooses later expiry
- **WHEN** duplicate forms expire at different non-nil times
- **THEN** the single emitted Tuple uses the later UTC instant and repeated backfills produce the same key and expiry

#### Scenario: Old name removed too early
- **WHEN** an operator proposes removing the old schema name while an old-only writer is still active or drift remains
- **THEN** the recipe forbids removal and `--fix` until compatible writers are fully deployed and final verification passes

### Requirement: Caching recipe is bounded and privacy-safe
The caching recipe SHALL use complete versioned keys, persistent monotonic tuple versions, short Decision TTLs and privacy-safe identifiers, with executable invalidation examples.

#### Scenario: Decision caching contract
- **WHEN** an app adopts the documented policy cache
- **THEN** this key, invalidation, TTL, privacy and test contract applies:
The core README and caching guide SHALL present caching as an app-policy recipe with mankai-cache, not a built-in Engine cache. A cached Decision key MUST logically include the canonical subject, object and permission, a schema release, and a persistent tuple version. The schema release changes on every deploy affecting schema, refs, limits or policy semantics. The tuple version is an Integer incremented after every committed tuple-writing, deleting, backfill or reconciliation transaction, and after cleanup; a rolled-back transaction is not incremented.

The version entry MUST live in the same shared persistent cache, use `expires_in: nil`, and increase monotonically across processes and restarts. Decision entries ALWAYS use a short explicit `expires_in`, even when all tuples are permanent; when relevant tuples expire, the effective TTL MUST NOT exceed the earliest relevant expiry. The recipe uses a shared store on every process, never a per-process memory store.

The guide MUST demonstrate and warn that invalidation can be missed between commit and increment, on process crash or increment failure, through manual SQL or a writer that does not increment. A revoked allow or denied grant can therefore be served until its short TTL expires. This recipe is unsuitable where revocation must take effect immediately; such policies must bypass the cache or tolerate the documented window. Changing schema release makes old entries unreachable, and every schema, refs or limits deploy requires that change even when no tuple was written.

Cache keys and cache notification payloads are separate from authz's id-free events: mankai-cache events can expose the full key. The recipe MUST use a keyed digest such as HMAC over the canonical subject and object instead of raw personal ids, keep the secret out of the key and logs, and warn subscribers not to log sensitive decision keys. Schema release, tuple version, subject token, object token and permission each remain distinct key components so changing any one changes the key.

The key builder, schema-release behavior and tuple-version behavior SHALL have executable specs, not only prose. The examples MUST show `cache.increment(version_key, 1, expires_in: nil)` after commit and `cache.fetch(decision_key, expires_in: SHORT_TTL)` for decisions.

#### Scenario: Tuple version invalidates after commit
- **WHEN** an executable recipe spec caches an allow, commits a revoking tuple write and increments the shared version after commit
- **THEN** the next fetch uses a different key and recomputes a denial, while two cache instances observe the same increased nonexpiring version

#### Scenario: Schema release invalidates without a tuple write
- **WHEN** executable specs change the schema release for a schema, refs, limits or policy-semantic deploy
- **THEN** the decision key changes even though tuple version and all ids stay constant, and the old cached Decision is not used

#### Scenario: Every identity component matters
- **WHEN** key-builder specs vary subject, object, permission, schema release and tuple version one at a time
- **THEN** each variation changes the key, and the key contains neither raw id nor the HMAC secret

#### Scenario: Missed invalidation has a bounded stale window
- **WHEN** an executable fake-clock example commits a revocation without incrementing the version
- **THEN** it demonstrates the old allow until the short decision TTL and recomputation afterwards, alongside the warning against immediate-revocation use

#### Scenario: Per-process cache
- **WHEN** a reader considers the memory cache store
- **THEN** the guide rejects it because one process would keep serving revoked access after another process increments the version

### Requirement: Multi-tenant recipe
The README and explanation material SHALL document multi-tenancy as a schema recipe: globally unique ids, an `organization` guard in every permission, tenant admins, roles as data, time-limited support access, offboarding and one Engine per tenant when wanted. They MUST state that the gem has no notion of tenants, slices are code boundaries rather than request-selected tenants, repositories still scope by tenant, and public user wildcards are not used as tenant grants.

#### Scenario: Cross-tenant tuple
- **WHEN** a stray tuple grants a user of another tenant `editor`
- **THEN** the documented guard `all(:editor, from(:org, :member))` still denies without a separate tenant feature

#### Scenario: Per-tenant Engine
- **WHEN** an app chooses separate tables or databases per tenant
- **THEN** the recipe constructs and caches Engines in app code with synchronization and never resolves a tenant implicitly from a request

### Requirement: SQL README and demo file integration
The SQL README SHALL document its complete public and operational surface, and the demo SHALL include every file needed for a working authorization example.

#### Scenario: SQL and demo integration contract
- **WHEN** the SQL documentation and demo diff are inspected
- **THEN** this documentation, dependency, migration and backfill contract applies:
The SQL README SHALL cover the exact public SQL API (including `SQL.store(..., logger_key: "logger")`), `Hanami::Diagnostics::MissingTables` integration, both requires and CLI groups, `hanami authz install [--table=NAME]` followed by `hanami db migrate`, provider config (reading secrets from `target["settings"]`, never `ENV[...]`), why the table lives in the app database, snapshots and their BEGIN/COMMIT cost, MySQL `INNODB_TRX` `PROCESS` privilege and first-InnoDB-statement caveats, per-`Store`-instance MySQL InnoDB table probing (`TABLE_SCHEMA = DATABASE()`), structured SQLite warning (never `Kernel#warn`), SQLite busy handling, `size: 64`/`255` columns and exact byte collations (`ascii_bin`/`utf8mb4_0900_bin` on MySQL, `ascii_nopad_bin`/`utf8mb4_nopad_bin` on MariaDB, `:C` on PostgreSQL, `BINARY` on SQLite), indexes, formatted whole-second UTC expiry binding, cleanup scheduling, one table per schema, qualified tables and large-table migrations. It MUST say that install only writes an idempotent migration and neither starts a provider nor connects to the database.

The demo app SHALL include both path dependencies and refreshed `examples/demo_app/Gemfile.lock`; `lib/demo_app/authz_schema.rb`; the memory-in-test (`Hanami.env?(:test)`, never `ENV[...]`) and SQL-otherwise provider; an explicit `app/structs/greeting.rb` subclassing `DemoApp::DB::Struct` (never `Struct.new`) mapped in refs; owner, viewer and group relations and public wildcard support; the greeting policy; the authz table migration and the nullable `archived` greeting migration; an updated `config/db/structure.sql`; a minimal show action, route and escaped view; `app/operations/authz/backfill_greetings.rb` subclassing `DemoApp::Operation` (`Dry::Operation` with `step`); `# auto_register: false` on any non-registered `app/*.rb` files; and real `hanami authz` CLI smoke specs running through `examples/demo_app`'s Hanami bundle (keeping the root `Gemfile` Hanami-free). The backfill constructs real `Tuple` values with `Ref.wildcard("user")` and passes them to `write_each`; it MUST NOT pass a `user:*` fixture String to production `write_each` parsing.

#### Scenario: Demo boots cheaply in test
- **WHEN** the demo app is prepared in the test environment with a parseable but unavailable PostgreSQL URL
- **THEN** `authz.checker` and `policies.greeting_policy` resolve through the memory store without opening a database connection or starting a thread

#### Scenario: Public backfill uses explicit construction
- **WHEN** the backfill maps an existing greeting to a public viewer Tuple
- **THEN** it builds `Tuple.new(object: Ref.new("greeting", greeting.id), relation: "viewer", subject: Ref.wildcard("user"))`, writes it through `write_each`, and reruns without duplicates

#### Scenario: Demo integration files are complete
- **WHEN** the demo diff is inspected
- **THEN** route, view, both migrations, schema, provider, `DemoApp::DB::Struct` subclass, policy, `DemoApp::Operation` backfill, path dependencies, lockfile and regenerated structure.sql are all present and consistent

### Requirement: Demo request validation prevents wildcard and encoding exploits
The demo SHALL validate ids and user identity before constructing references, return 4xx for malformed input and hide denied or archived resources without reasons.

#### Scenario: Request validation contract
- **WHEN** the show action receives valid, missing, wildcard or malformed parameters
- **THEN** this validation, reference-construction and response contract applies:
The demo show action SHALL validate `id` as a positive Integer and require a `user` query parameter containing one valid user id of 1..255 characters. The user id must be valid UTF-8 and MUST reject `*`, whitespace, control characters, `#`, `@`, `:`, malformed encoding and non-String values before constructing a Ref. Invalid params return 422 when they reach action validation; a malformed request rejected earlier by Rack returns its 400 response. In every case the result is 4xx, never an uncaught 500, and no wildcard is constructed. A comment marks the query parameter as demo-only; real applications use authenticated identity.

After validation, the action builds `Ref.new("user", user_id)`, returns 404 for a missing greeting, and calls `require_allowed!(policy.view(...), deny_as: :not_found)`. Both view and edit policy methods deny `:archived` for an archived greeting, so the show request also hides archived resources. Response bodies MUST NOT expose policy reasons, and the view escapes greeting content.

#### Scenario: Invalid greeting ids
- **WHEN** request specs use missing, zero, negative, fractional or nonnumeric greeting ids
- **THEN** each receives a 4xx validation response and neither the repository nor Checker is called

#### Scenario: Wildcard user parameter
- **WHEN** a request uses `user=*`
- **THEN** it receives 422, `Ref.wildcard` is never called, and even a publicly viewable greeting is not returned for that invalid identity

#### Scenario: Malformed UTF-8 user parameter
- **WHEN** a request contains an invalidly encoded user id, whether rejected by Rack or action validation
- **THEN** the response is 400 or 422 with no uncaught encoding exception, no 500 and no authorization query

#### Scenario: Missing and hidden resources are indistinguishable
- **WHEN** a valid user requests a missing greeting and a greeting they may not view
- **THEN** both responses are 404 with the same reason-free body

### Requirement: Demo request and backfill specs with isolated memory state
Demo request specs SHALL exercise allow, deny, hidden, archived, invalid-input and backfill behavior with complete memory-store cleanup between examples.

#### Scenario: Demo request suite contract
- **WHEN** the demo request and backfill suite runs in random order
- **THEN** this coverage and isolation contract applies:
Demo request specs SHALL cover an allowed owner or viewer, a denied unrelated user, hidden-resource 404, an archived greeting, invalid ids and user params including wildcard and malformed UTF-8, and public access before and after running the backfill. They also rerun the backfill and assert one public Tuple per greeting. Archived edit policy behavior has a direct policy assertion in addition to its request coverage.

Each example MUST start with empty authz memory state via `examples/demo_app/spec/support/authz.rb`. The spec helper either supplies a fresh memory store before boot or, in an `after`/`ensure` hook, pages `authz.store.read(..., expired: true)` and deletes all returned Tuples through the Writer; it MUST NOT assume a nonexistent `clear` method. Cleanup includes wildcard and expired Tuples so one example cannot leak access into another.

#### Scenario: Allow and deny requests
- **WHEN** an owner requests their greeting and an unrelated valid user requests a non-public greeting
- **THEN** the owner receives 200 with the escaped message and the unrelated user receives the same 404 used for a missing greeting

#### Scenario: Archived request
- **WHEN** an otherwise allowed user requests an archived greeting
- **THEN** the response is 404 without `archived` in its body, and the edit policy also returns `deny(:archived)`

#### Scenario: Backfill changes a real request
- **WHEN** an unrelated valid user requests an existing non-public greeting before and after `backfill_greetings` runs
- **THEN** the first response is 404, the second is 200, a second backfill leaves one public Tuple, and cleanup removes it before the next example

#### Scenario: Cleanup proof
- **WHEN** one example writes public and expired fixtures and the next example reads the store
- **THEN** the next example sees zero Tuples regardless of fixture order

### Requirement: Demo database preparation is an owner and CI gate
The owner or CI SHALL migrate PostgreSQL, regenerate structure.sql and run the complete demo suite; local work MUST NOT start a database to bypass that gate.

#### Scenario: Demo delivery gate contract
- **WHEN** the demo change is verified locally and in CI
- **THEN** this ownership, migration and structure-review contract applies:
The demo's PostgreSQL migrations and specs MUST NOT be replaced by memory-store-only verification. The owner or CI SHALL prepare `DEMO_DATABASE_URL` with `HANAMI_ENV=test bundle exec hanami db prepare` from `examples/demo_app`, regenerate and inspect `config/db/structure.sql` so it contains both new migrations' structures and authz indexes, then run `make test/demo` from the repository root. CI's demo job runs those steps against its PostgreSQL service. Implementation work on a machine without the already provisioned database MUST leave this gate explicitly to owner or CI rather than starting a server or silently skipping it.

#### Scenario: CI demo job
- **WHEN** CI runs the demo job for this change
- **THEN** it applies all migrations, runs `make test/demo` against PostgreSQL and fails on any request, backfill or structure mismatch

#### Scenario: Structure regeneration review
- **WHEN** the owner prepares the demo database
- **THEN** the reviewed structure.sql includes the archived column, authz columns, unique key, by-subject and expiry indexes, and no hand-edited drift

### Requirement: Delivery verification and ownership boundaries
Delivery SHALL run every local package, CLI, test, changelog, OpenSpec, benchmark and docs gate, while owner or CI runs the full database matrix and demo without local database startup.

#### Scenario: Delivery gate contract
- **WHEN** the implementation is prepared for review and release
- **THEN** these checks, package assertions and ownership boundaries are mandatory:
Delivery SHALL run and record all locally available gates:

1. `openspec validate --all --strict`;
2. `make lint/all` (covering RuboCop, `lint/principles`, `lint/quality`, `lint/reek`, `lint/tools`, and `lint/shell`), `make test/principles`, `make test/quality`, and `scripts/changelog-check origin/<base>` with the actual pull-request base and full history;
3. `make test/all` three consecutive times, all passing in random order;
4. `make build PKG_DIR=<scratch>` followed by inspection of both built gem contents and installation into an isolated gem location, then require and Zeitwerk eager-load smoke for core and SQL;
5. the real Hanami CLI subprocess smoke required by `authz/hanami-integration`, using the built and installed gems (through `examples/demo_app`'s Hanami bundle or an isolated Hanami install while keeping the root `Gemfile` Hanami-free) rather than only direct command instantiation;
6. `make bench/authz` once on SQLite, retaining its comparative report without applying performance thresholds; and
7. `make docs/build` in strict mode.

Package inspection MUST include licenses, READMEs, provider, testing (`store_examples.rb` and `store_contract.rb`), `hanami_diagnostics.rb`, CLI entry points and the SQL migration template, and exclude `bench/` from the packaged SQL gem. Changelog fragments exist for both gems. Local verification uses SQLite and MUST NOT run `db/up`, start Docker or Podman, or provision PostgreSQL, MySQL or MariaDB. The owner or CI MUST additionally run the full five-SQL-gem matrix (plus `test/hardening-sql`) on SQLite and every supported database version and the migrated demo gate above; those are release gates, not unreported skips.

#### Scenario: Built package install smoke
- **WHEN** both newly built gem files are installed into the isolated location and a fresh process requires and eager-loads them
- **THEN** all expected runtime files and the SQL template load from the installed packages, no source-tree path is needed, and the real CLI smoke discovers the expected commands

#### Scenario: Repeated full suite
- **WHEN** `make test/all` is invoked three times in a row
- **THEN** all three runs include both authz suites and pass, proving no order-dependent leaked memory state

#### Scenario: Local verification has no database side effects
- **WHEN** an implementer runs the local gate list on a machine with only SQLite
- **THEN** no container or database server is started and the full matrix and PostgreSQL demo remain explicitly assigned to owner or CI

#### Scenario: Full delivery matrix
- **WHEN** owner or CI performs the remaining release gates
- **THEN** all five SQL gems (plus `test/hardening-sql`) run against SQLite and every configured PostgreSQL, MySQL and MariaDB version, and the migrated demo suite and strict docs build pass before release

### Requirement: Excluded names
Code, comments, commit messages, PR descriptions, and documentation introduced by this change MUST follow repository naming and attribution policy: no competing-framework names or AI attribution markers, without rewriting pre-existing documentation.

#### Scenario: Search
- **WHEN** introduced files are searched for excluded competing-framework names and AI attribution markers
- **THEN** there are no unreviewed matches and pre-existing documentation is not rewritten
