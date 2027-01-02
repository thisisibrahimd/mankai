# Design

## Context

This change adds phase 1 relationship-based authorization to Mankai. The 13 deltas under
`openspec/changes/add-mankai-authz/specs/authz/` are the behavioral source of truth. This file turns them into
one implementation plan: repository layout, public values and APIs, algorithms, storage mechanics, integration,
documentation, and verification. No section refines or overrides another; each rule has one normative home.

The repository baseline is current `main` (20 principles in `PRINCIPLES.md`, zero-baseline `tools/principles/`
RuboCop and cross-file CI linters, `tools/quality/` `rubocop-performance`/`rubocop-rspec`/Reek checks,
`tools/hardening/` deterministic hardening suite, and the nine gems listed in section 1). Read `AGENTS.md`,
`PRINCIPLES.md`, the proposal, every delta, and this design before implementation.

## Goals / Non-Goals

**Goals:**

- Add a core gem and a Sequel adapter that keep authorization tuples in the application's own database.
- Answer checks, explanations, and object listings from one schema without letting discovery manufacture an
  allow proof.
- Fail closed on depth, budget, truncation, unstable isolation, storage errors, and malformed persisted data.
- Keep references immutable and exact, wildcards explicit, event payloads free of object and subject ids, and
  the core independent of Hanami.
- Provide safe adoption, reconciliation, rollout, caching, testing, demo, and operational guidance.

**Non-Goals:**

- Tenants as a gem concept, attribute conditions in schemas, a policy base class, route or view guards, an HTTP
  API, compatibility with an external authorization service, `lookup_subjects`, SQL lookup fast paths, a built-in
  authorization-proof cache, read replicas, consistency tokens, or background threads.
- Settings, hooks, or extension points whose only purpose is to support unimplemented future work.

## Decisions

**D1. A frozen Ruby schema with four operators.** `Schema.define` builds deeply immutable `Data.define` values for
`any`, `all`, `but_not`, and `from`. Static graph validation rejects Symbol-only cycles and recursive negation;
data recursion through permitted paths is handled by local positive-proof cuts.

**D2. Exact immutable references.** Identifiers are validated UTF-8, compared without normalization, and ordered
by unsigned UTF-8 bytes. Wildcards have one constructor and a positional acceptance matrix, so request text cannot
be promoted into a public grant.

**D3. Three-valued checks.** Evaluation is `:yes`, `:no`, or `:unknown`. Only a complete positive path allows.
Depth, budget, and truncated reads produce `:unknown`; operator evaluation still allows a later decisive operand
to determine the result where the truth rules permit it.

**D4. Stable snapshots and one time per public read.** Every nonempty Checker read and relevant CLI read uses one
clock reading and one logical snapshot; the documented empty `check_many` fast path reads neither. Store-owned SQL
snapshots use PostgreSQL `REPEATABLE READ`/`SERIALIZABLE`, MySQL-family `REPEATABLE READ`, or a stable SQLite
transaction with `read_uncommitted = 0`. Joined snapshots must prove the actual current transaction's accepted
isolation on the same connection; weak or unknown isolation raises `SnapshotIsolationError` before an authorization
read. MySQL-family tables must use InnoDB.

**D5. Lookup is discovery plus independent checks.** Candidate discovery may share metadata and candidate sets.
Every candidate's final evaluation gets a fresh memo and full per-check budget, while a separate page budget may
interrupt it. Returned ids therefore agree with standalone checks under the same conditions, including denial by
`:limit` or `:max_depth`.

**D6. The Writer owns all mutation.** It validates before writing, returns expected failures as values, preserves
stable upsert identity, and never retries database errors internally. SQL writes and bulk deletes use explicit
transaction and locking boundaries.

**D7. Current schema filters authorization reads.** Well-formed stored rows that the schema no longer allows are
inert to the engine but remain visible to raw reads and verification. Physically malformed SQL rows instead raise
`StorageFormatError` and require deliberate manual repair.

**D8. Explicit integration.** `Engine` is the plain-Ruby wiring point. The provider implements `prepare`, `start`,
and an explicit no-op `stop` (`Mankai/ProviderLifecycle`): `prepare` validates `notifications_key` and registers
the four `mankai.authz.*` events up front without touching any store or thread; `start` performs cheap validation
and registration (retry-safe); `stop` does not own or close application connections. Core and SQL CLI files use
direct `Hanami::CLI.register "authz"` registration under one prefix (intentionally choosing direct registration
over `CLI.installers`, matching `mankai-sockets` and avoiding class-level installer state) and load only when
Hanami's CLI base class is already present. `mankai-authz-sql` ships `Hanami::Diagnostics` missing-table
integration (principle 20).

**D9. Id-free notifications and structured warnings.** Four events (`EVENTS = %i[check expand lookup write].freeze`)
are registered up front in `prepare`. Payloads contain only documented counts, namespaces, permissions, reasons,
completeness, failure symbols, exception class names, and monotonic timing. Diagnostic warnings (such as SQLite's
missing busy-handler advisory) use `Hanami::UniversalLogger`-compatible structured kwargs with `$stderr.write`
fallback and never call `Kernel#warn`.

**D10. Phase 1 documentation is executable where safety depends on it.** Adoption covers drift prevention and
rolling renames. The optional application-policy cache uses versioned privacy-safe keys and bounded TTLs, and its
missed-invalidation window is explicit. The demo exercises request validation and public backfill through real
public APIs.

## Risks / Trade-offs

- Several logical reads may be needed for a check. Budgets bound work, expansion exposes the shape, and the
  benchmark reports measurements without imposing performance thresholds.
- A store-owned SQL snapshot adds transaction statements to each public read. Joining an accepted application
  transaction avoids a second connection and includes uncommitted application writes, but requires stable
  isolation.
- **MySQL/MariaDB joined-snapshot `INNODB_TRX` prerequisites (intentional P17 trade-off).** Proving actual open
  transaction isolation on MySQL/MariaDB via `INFORMATION_SCHEMA.INNODB_TRX` requires the server-global `PROCESS`
  privilege (which exposes `SHOW FULL PROCESSLIST` / `TRX_QUERY` across the server and may be disallowed on managed
  least-privilege roles) and requires an InnoDB statement to have executed before `store.snapshot` (because InnoDB
  starts transactions lazily). Apps without `PROCESS` or running check-before-write transactions use store-owned
  `REPEATABLE READ` snapshots instead.
- Large recursive or public lookups can be incomplete. Sentinel-based candidate limits, frontiers, page-scoped
  completeness, and explicit stop reasons prevent an incomplete listing from masquerading as success.
- **Memory store synchronization (intentional P3 trade-off).** `Stores::Memory` holds its reentrant `Monitor`
  across both `transaction` and `snapshot` blocks (as well as every other public operation) to serialize
  multi-batch mutations and provide deterministic serialized-writer snapshots in tests/development (and cannot
  roll back). Applications needing non-blocking MVCC snapshots or domain-and-tuple rollback must use a
  transactional SQL store.
- Sorted writes reduce deadlocks but do not eliminate them. Only a whole idempotent application transaction may
  be retried by application code.
- The documented application-policy cache can serve stale decisions until its short TTL after missed
  invalidation. It is unsuitable for immediate-revocation requirements.

## Migration Plan

Install the migration, declare the schema and `refs`, enable same-transaction dual writes, backfill through
`write_each`, reconcile application-owned coverage and drift, run `doctor` and read-only `verify`, shadow through
an application policy, then enforce. Section 6 defines concurrent backfill safeguards and the three-deploy rename
procedure. Removal is application-owned: remove the provider and policy wiring, then deliberately drop the table.

## Open Questions

None. The deltas and this design settle the phase 1 behavior and delivery boundaries.

## Implementation reference

Cross-references such as 3.5 and 4.12 point within this reference. Sections 0–14 retain their established roles
so implementation tasks can cite them directly.

### 0. Goal, scope and ground rules

Add:

- `gems/mankai-authz`: immutable `Data.define` values, schema validation, check/expand/lookup, Writer, memory
  store, Engine, provider (`prepare`/`start`/`stop`), action helper, notifications, direct CLI registration, and
  opt-in testing helpers (including RSpec `store_examples.rb` and Minitest `store_contract.rb`).
- `gems/mankai-authz-sql`: the public Sequel Store and Migration APIs, `Hanami::Diagnostics` missing-table
  integration, migration template, direct `install` command, and an unpackaged deterministic benchmark.
- Demo, repository tooling (`tools/principles/checks/docs_and_repo_checks.rb`, `.reek.yml`, Makefile, CI,
  database matrix), documentation, changie state, and lockfile updates.

Ground rules:

1. Follow every one of the 20 principles and review items in `PRINCIPLES.md` and pass `make lint/all` (including
   all `Mankai/*` RuboCop cops, `scripts/principles-check.rb` at zero baseline, `lint/tools`, and
   `lint/quality` covering `rubocop-performance`, `rubocop-rspec`, and Reek). Business rules stay out of
   providers and CLI classes. The core loads and runs without Hanami.
2. Keep `openspec/config.yaml` unchanged. Follow the repository's branch/worktree workflow and never commit, push,
   tag, or release without owner approval.
3. Local database work uses SQLite only. Do not start Docker, Podman, or a database server. Server-adapter and
   PostgreSQL demo gates belong to owner or CI.
4. Ruby is `>= 3.3`; every new Ruby file starts with `# frozen_string_literal: true`. Every class, module,
   `Data.define` constant, `attr_reader`, constant, and method has YARD `@api public` or `@api private` and
   `@since 0.1.0` (`Mankai/YardApiAndSince`, never tagging private methods `@api public`). Freeze every constant
   collection (`Mankai/FrozenConstantCollections`), check optional keys with `Hash#key?` / `!val.nil?`
   (`Mankai/KeyPresenceCheck`), guard any `rescue LoadError` with an exact `exception.path == ...` check
   (`Mankai/ExactLoadErrorGuard`), never use `Struct.new` (`Mankai/NoStructNew`), `Sequel.lit`
   (`Mankai/NoSequelLit`), `eval` (`Mankai/NoUnsafeEval`), or `Kernel#warn` (`Mankai/NoKernelWarn`). Only sections
   4.13 and 5.1 define the new public API.
5. Do not add mutable class-level registries, globals, monkey patches, arbitrary method dispatch, or speculative
   APIs. Follow repository naming and attribution rules (no competing-framework names or AI attribution markers).
6. New gemspecs use `authors = ["Mankai contributors"]`, `required_ruby_version = ">= 3.3"`, MIT licensing,
   `homepage`, `source_code_uri`, `changelog_uri`, `github_repo`, `rubygems_mfa_required = "true"`, explicit
   `files` excluding `spec/` and `bench/`, and no personal-author template. Copy the contributor LICENSE from
   `gems/mankai-sockets/LICENSE`. The SQL gemspec declares `mankai-authz` (`~> 0.1.0`), `sequel` (`~> 5.70`),
   `zeitwerk` (`~> 2.6`), and `spec.metadata["hanami_diagnostics"] = "lib/mankai/authz/sql/hanami_diagnostics.rb"`.
7. Each gem owns `.changie.yaml` (with explicit `versionFormat: '## [{{.Version}}] - {{.Time.Format "2006-01-02"}}'`),
   `.changes/header.tpl.md`, `.changes/unreleased/`, version replacement state, and a generated `CHANGELOG.md`. Add
   an unreleased fragment for each gem with `make changie/new GEM_NAME=<gem>`; never hand-edit generated changelog
   output. Refresh both `Gemfile.lock` and `examples/demo_app/Gemfile.lock` after dependency changes.

### 1. The repository today

Current `main` contains these nine gems:

```text
mankai-id
mankai-jobs       mankai-jobs-sql
mankai-cache      mankai-cache-sql
mankai-sockets    mankai-sockets-sql
mankai-workflows  mankai-workflows-sql
```

Relevant current layout, relative to the worktree root:

```text
Gemfile, Gemfile.lock             root path dependencies and development/test bundle (no hanami)
Makefile, tasks/Makefile.*       build, lint, test, database, docs, changie and release targets
.reek.yml, .rubocop.quality.yml  Reek config (excluding gem spec/) and rubocop-performance/rspec config
tools/principles/                 27 Mankai/* RuboCop cops and cross-file CI checks (zero baseline)
tools/quality/                    rubocop-performance, rubocop-rspec, and Reek quality checks
tools/hardening/                  deterministic adversarial, concurrency, and SQL hardening specs
scripts/                         build-gems, test-matrix, db-matrix, lint-principles, lint-quality, principles-check.rb, reek-check.rb
.github/workflows/               lint.yml, test.yml, docs.yml, db-matrix.yml, release.yml
PRINCIPLES.md, AGENTS.md         20 Hanakai principles and current contributor commands
README.md                        repository gem table
docs/, zensical.toml              Diátaxis documentation and navigation
examples/demo_app/               separate Hanami 3 bundle (including hanami-cli) and PostgreSQL specs
openspec/config.yaml             current OpenSpec configuration; leave unchanged
gems/<gem>/                      .rspec, pinned .rubocop.yml, gemspec, changie state, lib/, spec/
```

Use these existing post-alignment patterns on `main`:

| Source | Pattern to reuse |
|---|---|
| `gems/mankai-cache/lib/mankai/cache.rb` | Zeitwerk setup, manual requires for ignored files, provider-source registration |
| `gems/mankai-cache/lib/mankai/cache/instrumenter.rb` | Thread-safe up-front notification registration (`EVENTS = %i[...]`) and `Instrumenter::NULL` |
| `gems/mankai-cache/lib/mankai/cache/provider_source.rb` | dry-system settings and `prepare`/`start`/`stop` provider lifecycle |
| `gems/mankai-cache/lib/mankai/cache/testing/{store_examples,store_contract}.rb` | Explicitly required RSpec shared examples and Minitest contract module under `lib/` |
| `gems/mankai-jobs/lib/mankai/jobs/testing.rb` | Minitest assertion style and useful diagnostics |
| `gems/mankai-sockets/lib/mankai/sockets/cli.rb` | Direct CLI registration and `out`/`stdout`, `err`/`stderr` Hanami 3.0/3.1 output helper |
| `gems/mankai-cache-sql/lib/mankai/cache/sql.rb` | Gateway resolution, `hanami_diagnostics.rb` Zeitwerk ignore, structured SQLite busy-handler warning (`$stderr.write` fallback, no `Kernel#warn`) |
| `gems/mankai-cache-sql/lib/mankai/cache/sql/{hanami_diagnostics,diagnostics}.rb` | `Hanami::Diagnostics` missing-table diagnostic and unit spec |
| `gems/mankai-cache-sql/lib/mankai/cache/sql/store.rb` | Sequel upsert adaptation with zero `Sequel.lit` |
| `gems/mankai-cache-sql/lib/mankai/cache/sql/migration.rb`, `templates/` | `ALLOWED_DSLS` validation, no-`eval` Ruby `Sequel.migration` in `apply`, and packaged ERB template |
| `gems/mankai-cache-sql/spec/support/database.rb` | SQLite default, empty URL handling, busy handler, adapter setup |
| `gems/mankai-sockets/{mankai-sockets.gemspec,LICENSE}` | Current contributor gemspec/LICENSE metadata (`github_repo`, `rubygems_mfa_required`) |
| `tasks/Makefile.test`, `tools/principles/checks/docs_and_repo_checks.rb`, `scripts/test-matrix`, workflows | Aggregate, principles-check, and matrix wiring |

Run gem specs from their gem directories, or use `make test/authz` and `make test/authz-sql` from the worktree
root. SQL specs default to SQLite; empty `DATABASE_URL` is unset.

### 2. Dependencies, loading and packaging

Runtime dependencies are limited to:

| Gem | Constraint | Used by |
|---|---|---|
| `dry-system` | `~> 1.1` | `mankai-authz` provider source |
| `dry-monads` | `~> 1.6` | `mankai-authz` Writer results |
| `zeitwerk` | `~> 2.6` | **both** `mankai-authz` and `mankai-authz-sql` loaders (declared in both gemspecs) |
| `sequel` | `~> 5.70` | `mankai-authz-sql` |

Do not add `dry-schema`. Application actions validate request input; value objects validate references. Do **not**
add `hanami` or `hanami-cli` to the root `Gemfile`, preserving standalone Hanami-free unit suites across all gems
(principle 12). Unit CLI specs in `gems/mankai-authz` and `gems/mankai-authz-sql` use lightweight CLI test stubs
(matching `mankai-jobs` and `mankai-sockets`), while real `hanami authz ...` subprocess CLI smoke tests run through
`examples/demo_app` (which already bundles Hanami 3 and `hanami-cli`).

Core and SQL have `lib/mankai-authz.rb` and `lib/mankai-authz-sql.rb` entry shims in addition to their namespaced
entry files. Loaders ignore version, errors, CLI, testing, SQL `hanami_diagnostics.rb`, and SQL template paths as
appropriate and require them explicitly. `require "mankai/authz"` does not load testing frameworks, shared
examples, Minitest contracts, or CLI code. SQL requires core before applying the same conditional CLI rule, making
either external require order deterministic. Any optional `rescue LoadError` checks exact `exception.path`.

Gemspec file lists include licenses, READMEs, changelogs, gemspecs, runtime entry points, provider/CLI/diagnostics
files, packaged testing helpers (`testing.rb`, `store_examples.rb`, `store_contract.rb` — none unconditionally
requiring `rspec` or `minitest`), and SQL templates. `bench/` and `spec/` remain outside the gem packages. Package
verification uses the built artifacts, not source-tree paths.

### 3. Concepts and semantics

#### 3.1 References, exact encoding, wildcards and expiry

`Ref`, `SubjectSet`, and `Tuple` are frozen `Data.define` values. Constructors and parsers accept only their
documented types; they never call arbitrary `to_s`.

- `Ref.new(namespace, id)` takes a String namespace and a String or Integer id, and
  `SubjectSet.new(namespace, id, relation)` takes a String namespace, a String or Integer id, and a String
  relation. In both constructors, Integer ids are range-checked before `.to_s`
  (`id >= 10**255 || id <= -(10**254)` raises `InvalidRefError` immediately without allocating huge strings) and
  become decimal frozen UTF-8 Strings. Tuple object and subject must already be value objects (with
  `Tuple.new(object:, relation:, subject:, expires_at: nil)` defaulting `expires_at` to `nil` and raising
  `ArgumentError` for non-`Time`/non-`nil` `expires_at`); `writer.tuple` is the domain-object coercion edge.
- Text forms are exactly `ns:id`, `ns:id#relation`, and `ns:id#relation@subject`. Parsers reject missing, empty,
  or extra components. `Tuple#to_s` omits expiry. `Tuple#key` is
  `[object_namespace, object_id, relation, subject_namespace, subject_id, subject_relation]`, with `""` for a
  plain subject's relation; it is also the lock-order and byte-sort key.
- Schema namespaces and relation/permission names match `/\A[a-z][a-z0-9_]{0,63}\z/`. Ids contain 1–255 Unicode
  codepoints, not bytes. Reject U+0000, every Unicode `Cc` control, every Unicode `White_Space` codepoint, `#`,
  `@`, and `:`.
- Validate `valid_encoding?` (including on `US-ASCII`, because Ruby permits invalid high-bit bytes tagged
  `US-ASCII`) before length or regular expressions. Accept well-formed UTF-8 and valid 7-bit US-ASCII; copy
  US-ASCII bytes unchanged and expose frozen UTF-8. Reject malformed UTF-8, invalid US-ASCII, ASCII-8BIT even when
  its bytes could be valid UTF-8, UTF-16, and every other encoding. Never transcode, scrub, retag arbitrary bytes,
  normalize Unicode, or case-fold. References raise `InvalidRefError`; the schema DSL raises `SchemaError`.
- Comparison is exact, including case and Unicode composition. Ordering is ascending unsigned UTF-8 bytes of each
  key component. Thus composed and decomposed spellings differ and `"10"` precedes `"9"`.
- Deep-copy and recursively freeze all public Strings, Arrays, and Hashes, including nested Hash keys and values,
  never freezing caller-supplied collections in place (`Mankai/NoInPlaceFreeze`). This applies to constructor
  input, tuple keys, schema maps and operands, subject entries, tree children and subjects, lookup ids, page
  tuples, stats, and returned query collections. Caller mutation and mutation through an exposed component cannot
  change a value or its hash.

`expires_at` is converted to UTC and truncated to whole seconds. `live?(now)` is false when
`expires_at <= now`. Tuple identity excludes expiry. Upsert replaces expiry in either direction without changing
identity, insertion position, or `created_at`.

**Wildcard matrix.** `Ref.wildcard(namespace)` is the sole public wildcard constructor and uses a private internal
path, not a public allow keyword. `Ref.new` and `Ref.parse` reject `*`.

| Position | Rule |
|---|---|
| Tuple object, every Checker/lookup subject, SubjectSet id, CLI `tuples --object` | Always reject with `InvalidRefError` |
| `Tuple.new` subject | Accept a wildcard value; schema validation decides whether the relation permits it |
| `Tuple.parse` and tuple-subject `Coerce` | Accept wildcard text only with `allow_wildcard: true`; the option never applies to object or set id |
| Ordinary `Coerce`, request-facing APIs, and all other text positions | Reject wildcard text |
| Internal exact store read, exact `delete_all(subject:)`, and CLI `tuples --subject` | Accept `Ref.wildcard`; only this CLI filter may opt into wildcard text |
| Sandbox fixture Strings | Opt into wildcard tuple subjects only; subsequent Checker/Writer coercion remains strict |

For `read(subject:)` and `delete_all(subject:)`, an ordinary `Ref(ns,id)` matches plain and subject-set rows with
that namespace/id and any subject relation, but never `ns:*`. `Ref.wildcard(ns)` matches only the exact plain
wildcard triple. A `SubjectSet` matches only its exact triple. Wildcard deletion requires the value object; text
`"ns:*"` through ordinary Writer coercion raises before mutation.

Ids must be globally unique within a namespace across the application and every tenant, and never reused while
tuples remain. Documentation explains that per-tenant sequences require UUIDs or tenant-prefixed ids.

#### 3.2 Schema definition and deterministic graph validation

`Schema.define` evaluates a builder block and returns a deeply frozen independent `Schema`; no class retains schema
state. A namespace without a block is a pure subject namespace. DSL names are Symbols converted only with
`Symbol#to_s`, then encoding- and name-validated. Relation and permission names share one namespace-local name
space.

`relation name, subjects: [...]` accepts only exact UTF-8 Strings of these forms:

- `"ns"`: plain objects;
- `"ns#rel"`: subject sets through a relation, never a permission;
- `"ns:*"`: explicit wildcard tuples.

Permissions use same-namespace Symbol references, `any` and `all` with at least two operands,
`but_not(base, excluded)`, and `from(relation, name)`. Declaration order is preserved. Expressions compile to
frozen `Schema::Expressions::{Ref,Any,All,ButNot,From}` values and are resolved through schema definitions, never
dynamic dispatch. `from` accepts only relations with plain subject entries, and every permitted target namespace
must define the target name.

Before graph analysis, reject malformed or duplicate declarations (including duplicate entries in a relation's
`subjects:` list), missing subject namespaces, subject-set entries that are not relations, missing expression
definitions, and invalid `from` sources or targets. Errors name the namespace and offending declaration. An empty
`Schema.define {}` is valid and returns an empty deeply frozen `Schema` (`namespaces == []`).

**Executable builder API.** `Schema.define` requires a zero-argument block and evaluates it with `instance_eval` in
a fresh builder; a missing block raises `ArgumentError`. `namespace(name, &block)` enters that namespace's nested
builder context, or declares a pure subject namespace without a block. `relation(name, subjects:)` requires a
nonempty Array of unique subject-type Strings. `permission(name, expression)` requires one expression. Symbols name
references, relations and permissions. Builder methods `any(*operands)`, `all(*operands)`, `but_not(base, excluded)`
and `from(relation, name)` return the corresponding frozen expression values; an operand is a Symbol or expression.
The complete example is:

```ruby
Mankai::Authz::Schema.define do
  namespace :user

  namespace :group do
    relation :member, subjects: ["user", "group#member"]
  end

  namespace :folder do
    relation :parent, subjects: ["folder"]
    relation :viewer, subjects: ["user", "group#member"]
    permission :view, any(:viewer, from(:parent, :view))
  end

  namespace :document do
    relation :parent, subjects: ["folder"]
    relation :viewer, subjects: ["user"]
    relation :banned, subjects: ["user"]
    permission :edit, all(:viewer, from(:parent, :view))
    permission :view, but_not(any(:edit, :viewer, from(:parent, :view)), :banned)
  end
end
```

`validate_tuple(tuple)` returns `nil` or exactly one reason, in this order:

1. unknown object namespace: `:unknown_namespace`;
2. absent relation/permission name in that object namespace: `:unknown_relation`;
3. name is a permission: `:not_a_relation`;
4. wildcard subject without its exact declaration: `:wildcard_not_allowed`;
5. any other disallowed plain or subject-set subject: `:subject_not_allowed`.

Return at the first failure. Subject namespace existence does not change rules 4–5.

The query API has these exact signatures and results; namespace/name query arguments are Strings:

| Method | Result and missing-name behavior |
|---|---|
| `namespace?(namespace)` | Boolean: whether the namespace exists |
| `namespaces` | Frozen namespace Strings in byte order |
| `relation?(namespace, name)` | Boolean: true only for a relation |
| `permission?(namespace, name)` | Boolean: true only for a permission |
| `definition(namespace, name)` | Frozen `Schema::Relation` or `Schema::Permission`; nil for an unknown namespace or name |
| `subject_types(namespace, relation)` | Frozen subject-type Strings for that relation; nil for an unknown namespace/name or a permission |
| `allows_subject?(namespace, relation, subject)` | Boolean for a non-wildcard Ref/SubjectSet; false for an unknown name, wildcard, or wrong type |
| `allows_wildcard?(namespace, relation, subject_namespace)` | Boolean: whether the exact `"subject_namespace:*"` entry exists |
| `subject_set_types` | Frozen, unique `"ns#relation"` Strings across the whole schema, in byte order |
| `validate_tuple(tuple)` | Nil or one reason using the precedence above |

`Schema::Relation` exposes `name` and `subject_types`; `Schema::Permission` exposes `name` and `expression`.
Expression values expose their declared fields. These returned values and their nested collections are deeply frozen.
For doctor only, `@api private` `Schema#relation_keys` returns frozen `[namespace, relation]` pairs in byte order. It
is an explicitly unsupported integration hook, not part of the public compatibility promise, and adds no class
state or public relation-mutation API.

**Definition graph.** After reference validation, create every `(namespace,name)` relation/permission node.
Symbol occurrences add `:symbol` edges. `from(r,n)` adds `:from` edges to `n` in every plain target namespace.
Operators and reads of source relation `r` add no edge. Every occurrence beneath an excluded `but_not` operand is
excluded-dominated, including through nested operators. Collapse duplicate source/target/kind/mark edges.

Use Tarjan's algorithm with deterministic ordering:

- roots: ascending `(namespace,name)` UTF-8 byte order;
- adjacency: target-node order, then `:symbol` before `:from`, then non-excluded before excluded;
- components: order of each component's smallest node;
- breadth-first paths: the same adjacency order.

First analyze the Symbol-only subgraph. Reject every multi-node SCC and every self-loop. For an offending SCC,
select the lexicographically smallest internal edge by source, target, and kind; find the shortest target-to-source
path by ordered BFS; include the resulting `ns#name -> ... -> ns#name` cycle in `SchemaError`.

Then analyze the full Symbol-and-`from` graph. Reject every SCC containing an excluded-dominated internal edge,
including a self-loop. Select the smallest such internal edge, identify it as excluded, and append the ordered-BFS
shortest target-to-source path inside that SCC. An excluded edge outside an SCC is valid. An SCC without such an
edge, including one with permitted `from` recursion, is valid and uses runtime data-cycle cuts.

#### 3.3 Check: one ordered three-valued algorithm

`check(subject:, permission:, object:)` validates and coerces all inputs before snapshot or store access. A subject
may be a non-wildcard `Ref` or a `SubjectSet` whose relation is a declared relation (a permission or missing relation
on a `SubjectSet` raises `UnknownPermissionError`). `permission:` accepts a String or Symbol naming **any declared
definition** (`schema.definition(object.namespace, name)` — both relations and permissions); non-String/non-Symbol
`permission:` raises `ArgumentError`, invalid permission-name syntax or encoding raises `InvalidRefError`, an
undeclared namespace raises `UnknownNamespaceError`, and a syntactically valid name absent from the object namespace
raises `UnknownPermissionError`. The same `permission:` and namespace/syntax error rules apply to `check_many`,
`expand`, and `lookup_objects`; non-Enumerable `objects:` in `check_many` raises `ArgumentError`. Read the clock
once, enter one `store.snapshot`, and use that `now` throughout. Store and snapshot exceptions propagate unchanged.

Evaluation starts at depth 0 with a per-call path set, memo, and budget. A subject-set hop or `from` hop adds one;
a Symbol reference does not. On entry to every definition `(object,name)`, perform exactly this order:

1. If depth is greater than `max_depth`, return `:unknown` without target cycle detection, memo access, or reads.
2. If the pair is active on the current path, return branch-local `:no` with cut pair `{pair}`.
3. Consult eligible memo state; hits perform no reads and charge nothing.
4. Otherwise evaluate the definition and its expression.

At exactly `max_depth`, identity, direct reads, relation subject-set enumeration, and the definition's own `from`
source read are still allowed; only deeper targets are refused.

For relation `r` on object `o` and subject `s`:

1. If `s == SubjectSet(o, r)`, return `:yes` without reads.
2. Check schema allowance for `s` on `(o.namespace, r)`:
   - For an ordinary `Ref` when **both** exact `s.namespace` and wildcard `"#{s.namespace}:*"` are declared,
     issue one `direct?(o, r, s, now, wildcard: true)` (one query, one budget unit).
   - When **only** exact `s.namespace` is declared (or when `s` is a `SubjectSet` whose `ns#rel` is declared),
     issue `direct?(o, r, s, now, wildcard: false)`.
   - When **only** wildcard `"#{s.namespace}:*"` is declared for an ordinary `Ref`, issue
     `direct?(o, r, Ref.wildcard(s.namespace), now, wildcard: false)`.
   - When neither is declared, issue no `direct?` read. Wildcards never match subject-set subjects.
3. If neither grants and the schema declares at least one `"ns#rel"` subject-set type for `(o.namespace, r)`,
   evaluate live schema-allowed subject-set tuples in `(namespace,id,relation)` byte order, one hop deeper. Stop
   at `:yes`; otherwise any `:unknown` beats `:no`. If no subject-set type is declared on `r`, skip
   `store.subject_sets` completely.

Never issue a direct or subject-set read already known to be schema-disallowed. Broader row reads discard
disallowed returned rows without following or raising, but those rows still count toward row caps and budget.
Expiry filtering occurs in the store before its limit.

Expression truth rules, in declaration or target order:

- Symbol `Ref`: evaluate the referenced definition on the same object and depth.
- `any`: stop at the first `:yes`; otherwise `:unknown` if any evaluated operand was unknown, else `:no`.
- `all`: stop at the first `:no`; otherwise `:unknown` if any was unknown, else `:yes`.
- `but_not(b,e)`: evaluate `b`; `:no` skips `e` and returns `:no`. Otherwise evaluate `e`; `e = :yes` returns
  `:no`. Only `b = :yes, e = :no` returns `:yes`; every other combination returns `:unknown`.
- `from(r,n)`: read live allowed plain subjects of `r` in `(namespace,id)` order and evaluate `n` one hop deeper.
  No targets is `:no`; otherwise combine exactly like `any`, stopping at the first `:yes`.

A data-cycle cut returns `:no` only for that branch; it never poisons the object, subject, or call globally. A
definition's cut pairs are the union of evaluated children's pairs minus its own pair. Operators pass unions
upward. Only evaluated branches set `unknown_below`; skipped branches contribute neither cuts nor unknown state.
Static recursive negation is already rejected by schema validation.

Memo entries store exactly `(value, depth)` where `value` is `:yes` or `:no` and `depth` is the computation depth
`d_comp`. Memoize every `:yes` (even if skipped or sibling branches had cuts/unknowns, because `:yes` is a complete
positive proof valid at any shallower or equal depth). Memoize `:no` only when its cut pairs are empty after
subtracting the definition's own pair and `unknown_below` is false. Never memoize `:unknown`. Reuse a memoized
entry only when `d_req <= d_comp`; a memo hit returns `value` with empty `cut_pairs` and `unknown_below: false`.
When `d_req > d_comp`, recompute after the depth guard: if recomputation produces `:yes` or an eligible `:no`,
update the entry's `depth` to `d_req`; if recomputation produces `:unknown` (or an ineligible `:no`), leave the
existing shallower entry untouched. Active-path cycle detection always precedes memo lookup.

**Budget.** `max_tuples_per_check` defaults to 10,000. Before each logical store call, decrement remaining by 1;
if it is below zero, mark exhausted and return `:unknown` without querying. `direct?` charges only that 1. After
the call charge, a row-returning read uses `limit: remaining + 1`. More returned rows than remaining marks
exhaustion and makes the whole node unknown, never a partial no; otherwise subtract returned rows. A store's
internal 500-subject chunks are one logical call. Once exhausted, every further required read is unknown without
querying, while independent positive proof that requires no such read still follows the operator rules. Final
unknown maps to `deny(:limit)` if the budget was exhausted anywhere, otherwise `deny(:max_depth)`.

Map `:yes` to `Decision.allow` and definitive `:no` to `Decision.deny(:no_path)`. Limits and cycles never supply an
allow proof.

`check_many` requires an `Enumerable` `objects:` (raising `ArgumentError` otherwise), deduplicates objects by exact
`Ref` equality, retains first occurrences, and returns a deeply frozen `Ref`-keyed Hash in that order. All objects
share one namespace, clock reading, snapshot, memo, and budget. Empty input is a special fast path: validate subject
coercion (including subject namespace existence and subject-set-is-relation) and permission-name type/syntax
(`ArgumentError` for non-String/Symbol, `InvalidRefError` for invalid syntax/encoding), skip object namespace-local
permission resolution, return `{}` without reading the clock or entering a snapshot, and emit the check event with
`namespace: ""`, the normalized permission String, and zero aggregates. Each object's reason is fixed when it
finishes, so shared-budget outcomes are order dependent. After exhaustion, every unstarted object immediately gets
`deny(:limit)` without memo access or reads, even if a memo entry could otherwise apply.

#### 3.4 Expand: complete static skeletons and observed-data truncation

`expand(permission:, object:)` uses the same input validation (accepting any declared relation or permission), one
clock, snapshot, schema filter, depth order, and logical-call/row budget as check. It never short-circuits
authorization operators. It returns a deeply frozen `Tree` with kinds `:union`, `:intersection`, `:exclusion`,
`:relation`, `:from`, `:depth_limit`, and `:cycle`. Every node has `object` (a non-wildcard `Ref`), `name` (a
frozen UTF-8 String), `subjects` (a frozen `Array` of plain or wildcard `Ref`s), `children` (a frozen `Array` of
`Tree`s), and Boolean flags `subjects_truncated`, `children_truncated`, and `read_truncated`. Operators use the
enclosing definition name; relation/from nodes use their relation `r`. Symbol references inline the referenced node
with its own name.

Union/intersection children include every operand in declaration order; exclusion always contains base then
excluded. `expand_children_limit` applies only to data-derived lists. Static operator children are never capped,
and static nodes have empty subjects and false flags. Exhaustion does not remove static positions: expansion
continues statically until a relation/from requires a read, then emits a `:depth_limit` placeholder for that
data-backed node (using `object` and relation name `r` for both `:relation` and `:from(r, n)`).

Depth refusal precedes target cycle detection and reads. Re-entering an active pair emits a `:cycle` leaf. A target
beyond `max_depth`, or a data-backed node whose required read cannot complete within budget, emits
`:depth_limit`. Placeholders identify the target `object` and `name` (for a budget-replaced `:from(r, n)` node,
`name` is `r`), have empty subjects and children, and have all flags false. Snapshot/store errors propagate instead
of returning a partial tree.

A relation or from node makes its own subjects read. After the call charge, use
`limit: min(remaining, 10_000) + 1`. If remaining is negative after the charge, or returned rows exceed remaining,
mark budget exhaustion and replace the whole node with `:depth_limit`; budget truncation takes precedence over the
10,000-row cap. Otherwise charge all returned rows. If rows exceed 10,000, retain only the first 10,000, discard
the sentinel, and set `read_truncated`; fewer rows leave it false.

Stores have already removed expired rows. Discard schema-disallowed returned rows, while counting them toward
budget and the read cap. Split retained relation rows into allowed plain/wildcard `subjects` and allowed set
`children`; a from node has empty subjects and one child per allowed plain target. Use exact subject
`(namespace,id,relation)` byte order.

For each list independently, `expand_children_limit = N` keeps the first N observed allowed entries.
`subjects_truncated` is true exactly when observed subjects exceed N; `children_truncated` is true exactly when
observed children exceed N. Read truncation sets neither flag. From `subjects_truncated` is always false. Child
expansion still follows depth/cycle rules for retained set/target entries.

`Tree#to_h` emits keys in this exact order: `kind:`, `object:`, `name:`, `subjects:`, `children:`,
`subjects_truncated:`, `children_truncated:`, `read_truncated:`. Kind is a Symbol; object/name/subject text are
Strings; children recursively become Hashes; flags are Booleans. Every node has all eight keys.

`Tree#to_text` starts each line with `kind object#name`, indents children by two ASCII spaces, and appends nonempty
relation subjects as `": "` plus comma-space-joined text. Append suffixes in order: `" (+ more)"`,
`" (+ more children)"`, and `" (+ more rows)"` for the corresponding flags. Render real children only, join with
`"\n"`, and add no trailing newline or synthetic marker line.

#### 3.5 Lookup: deterministic discovery, independent authorization and paging

`lookup_objects(subject:, permission:, namespace:, after: nil)` returns `Lookup(ids:, complete:, next_after:)` with
ids in ascending byte order. It is a listing aid, not an authorization credential; protected actions still perform
a fresh check.

**Input and page boundaries.** Validate subject, permission, namespace, and cursor before entering a snapshot.
`after` is nil or a String satisfying the ordinary non-wildcard id grammar; the object need not exist. Read the
clock once and hold one `store.snapshot` around all discovery and final evaluations for this page. Internal final
evaluations open no snapshots and read no additional times. Separate pages use separate snapshots, times, discovery
state, and memos. Any store error aborts and propagates; never return a partial or merely incomplete Lookup after
an error. Emit one lookup event and no check events for internal evaluations.

**Normalized logical subject reads.** Both `memberships` and `objects_with` first represent subjects as
`(subject_namespace, subject_id, subject_relation)` triples. `memberships` adds `(ns,"*","")` for every ordinary
`Ref(ns,id)` and never infers a wildcard from a SubjectSet. `objects_with` matches exactly the triples supplied and
does not infer a wildcard from an ordinary Ref; discovery explicitly filters `reachable_subjects` through
`schema.allows_subject?` for the queried `(namespace, relation)` and adds `Ref.wildcard(subject.namespace)` **only
when the input `subject` is an ordinary `Ref` (never a `SubjectSet`)** and `schema.allows_wildcard?(namespace,
relation, subject.namespace)` is true. Deduplicate, binary-sort, and chunk normalized triples into at most 500 per
physical query. After argument validation, an empty normalized list returns no results and issues no physical query.

Each physical memberships chunk selects distinct logical `(object_namespace,object_id,relation)` results in that
binary order before its limit. Each objects_with chunk selects distinct `object_id`, applies eligible `after`,
orders by id in binary order, then limits. Every chunk uses the logical read's requested limit. Read every nonempty
chunk, merge, deduplicate by the same logical key, binary-sort globally, and only then apply the logical read's
global limit. Physical duplicates and chunk boundaries cannot hide truncation.

**Reachable memberships.** Start from the input subject. Each semi-naive round queries only sets added in the
previous round, retains only object/relation pairs listed in `schema.subject_set_types`, deduplicates and sorts
them. A SubjectSet input never gains wildcard membership. After a round at `max_depth` that adds sets, run exactly
one confirmation round. No additions proves convergence; additions mark a global cut and are retained only for the
current discovery pass, with no further membership round. A truncated round similarly retains its safe ordered
prefix for current-round candidate discovery, marks a global cut, and starts no next round.

Whenever candidates for relation `q` in namespace `x` are computed for SubjectSet subject `x:y#q`, add id `y` as an
identity-rule candidate. It is independently checked like every other candidate.

**Candidate-producing positions.** Discovery follows relation reads, Symbol references, every `any` operand, only
the first `all` operand, only the base of `but_not`, and `from(r,n)` only when it occurs in one of those positions.
Other intersection operands and the excluded operand perform no discovery work; final evaluation still evaluates
them normally. A candidate-producing `from(r, n)` discovers target candidates of `n` across every plain target
namespace allowed by `r` (in binary namespace order), merges/deduplicates/sorts the resulting target `Ref`s, and
issues **one combined logical `objects_with(owner_namespace, r, all_discovered_target_refs)` call** (1 logical
budget call and, when after-eligible, 1 `N+1` frontier).

**Deterministic recursive SCC fixpoint.** Build the discovery graph from candidate-producing Symbol and `from`
dependencies. A multi-node SCC or self-edge is a recursive group. Process SCCs dependency-first; break topological
ties by binary member-key vectors. Order members by `(namespace,name)`, allowed from-target namespaces and deltas
by binary order, and propagation-ready ties by member-key vectors. Deduplicate and sort every set and delta before
use.

For each recursive group:

1. Round 0 computes every member's non-recursive candidate parts, including outside dependencies but excluding
   internal recursive `from` edges. Propagate seeds through internal Symbol and non-`from` candidate edges in
   dependency-first order. Each member's full set and initial delta contain all round-0 additions.
2. Rounds 1 through `max_depth` apply each internal recursive `from` exactly once to only the referenced source
   member's previous-round delta. Add new ids, then propagate this round's additions through Symbol/non-`from`
   candidate edges. The next delta is exactly the newly added ids from both steps.
3. Stop when a round adds nothing. If round `max_depth` adds ids, run one confirmation round. No additions proves
   the fixpoint. Additions there mark a global cut; retain them and their current-round non-`from` propagation as
   candidates, but do not seed another round.

A truncated recursive delta follows the same safe-prefix rule as memberships: current-round propagation only,
global cut, no subsequent recursive-from round. A non-after-eligible objects_with truncation is also a global cut.

**After pushdown and retained frontier.** An `objects_with` read is after-eligible only when it directly produces
candidates for the target `(namespace,name)`, or for a non-recursive same-namespace name feeding the target solely
through Symbol references, `any`, first `all`, or `but_not` base. Specifically, for a non-recursive `from(r, n)` in
an after-eligible position:
- the **inner target discovery** of `n` crosses `from` and is **never** after-eligible (all intermediate-namespace,
  `from`-source, and recursive reads omit `after`);
- the **outer relation read** `objects_with(target_namespace, r, all_discovered_target_refs)` directly produces
  target ids in one combined logical call across all allowed target namespaces and **is** after-eligible (so
  paginating a folder containing more than `max_lookup_candidates` documents advances cleanly via `after` and its
  retained frontier).

After-eligibility is disabled for every read when the target belongs to a recursive group. It is positional even
when `after` is nil. Discovery memo keys include `(namespace,name,after_mode)`, where `after_mode` records
after-eligible pushdown mode even when its value is nil; it does not merely record whether the caller supplied a
cursor. Always apply the final `id > original_after` filter independently.

For every discovery row read (memberships and objects_with), decrement the lookup budget by one before querying;
below zero exhausts it without a query. After that call charge let `N = min(lookup_budget_remaining,
max_lookup_candidates)` and request `N + 1` logical results. More rows than the budget had remaining exhausts the
budget before candidate truncation is considered. Otherwise, more than `max_lookup_candidates` results proves
candidate truncation; subtract the returned rows. Discard the extra sentinel: it is never a candidate, cursor, or
frontier. Retain only the first `max_lookup_candidates` results.

An after-eligible truncated read's frontier is its last retained id. Combine multiple frontiers by binary minimum.
Non-after-eligible truncation has no frontier and is a global cut. Before final checks, deduplicate and sort all
retained candidates, drop ids less than or equal to original `after`, then drop ids beyond the smallest frontier.
Sentinel and beyond-frontier ids are reconsidered by the next page.

**Two budgets and independent final checks.** The page has `max_tuples_per_lookup` (default 100,000), charged by
logical calls and merged logical returned rows, never physical SQL statement counts or elapsed time. A chunked
logical read charges once. Discovery uses the two-limit rule above; zero remaining prevents another read and sets
the budget stop. A discovery budget stop ends the page before final checking begins.

Every retained candidate is evaluated in ascending id order with a fresh evaluation memo, fresh path/cut state,
and the full `max_tuples_per_check` budget. No authorization result or memo entry passes between candidates or
from discovery. The equivalent standalone check in this page's snapshot and `now` must allow; a final `:no_path`
is omitted definitively, and `:limit`, `:max_depth`, or any other unknown is omitted and marks the page
incomplete.

The page budget is additional accounting and never reduces or changes that per-check arithmetic. Instrument each
logical store call requested by a final evaluator: once its own budget permits the call, charge the page budget.
If the page call charge is exhausted, stop before querying and mark the candidate interrupted. If a permitted row
read returns more rows than the page had remaining, record actual usage, discard that candidate's unfinished
evaluation, and stop; do not truncate its per-check read to fit the page. Completed checks charge their actual
logical calls and rows. An interrupted candidate is not checked and is retried on a later page.

**Stop reason, cursor, and completeness.** Track stop reason separately from global cuts and unknown final checks.
Apply this precedence:

1. `:result_limit`: immediately when the current candidate produces the `max_lookup_results`th allowed id, stop
   and set `next_after` to that current last-checked id. This owns a frontier tie and after-eligible truncation
   beyond the cursor.
2. `:budget`: when the page budget prevents/interruption discovery or a final check before result limit wins, set
   `next_after` to the last candidate whose final evaluation completed. If none completed, return the original
   `after`, including a non-nil unchanged cursor; it is nil only when the original page had no cursor.
3. `:frontier`: after all retained candidates through the smallest frontier are processed without an earlier stop,
   set `next_after` to that frontier.
4. `:end`: otherwise set `next_after` to nil.

“Checked” includes allowed, definitive no-path, and completed unknown evaluations, but excludes interrupted
candidates. Cursors refer to checked ids, not only returned ids.

A global cut always forces `complete: false`; frontier and budget pages are always incomplete. A result-limit page
may be complete only when no global cut occurred and every candidate through its cursor was definitive;
after-eligible truncation and unchecked candidates beyond that cursor do not taint it. An end page is complete
only with no global cuts and no unknown final evaluations. Thus `complete: false, next_after: nil` is terminal
incomplete, not an empty complete listing.

Clients may continue automatically only while `next_after` is non-nil and strictly greater than the cursor supplied
for that page. An unchanged cursor after first-candidate budget exhaustion requires intervention. Whole-listing
completeness requires a normal final end page and completeness on every page. Unchanged schema, limits, and live
tuples give no cursor-induced duplicates or gaps; changes between pages provide no cross-page snapshot guarantee.

#### 3.6 Domain-object references (`refs`)

Every public reference API accepts a value object, exact text, or a domain object listed in `refs`. Conversion is
centralized in `Coerce`:

- **Coercion precedence:** `Coerce` recognizes `Ref` / `SubjectSet` values and exact `String` text **before**
  consulting `refs` ancestor mappings, so a broad mapping such as `Object => ...` can never shadow Strings or
  existing `Ref`/`SubjectSet` values.
- A String mapping selects that schema namespace and reads the domain object's `#id` explicitly.
- Matching examines the object's class, then its ancestors in order; the first listed mapping for the first match
  wins, allowing subclass overrides.
- At boot, String mappings must name declared namespaces. Callable mappings are checked for callability without
  invocation. Other keys/values raise `ConfigurationError` before store access.
- On use, invoke `mapping.call(domain_object)` with exactly one positional argument and no keywords or context.
  Incompatible-arity `ArgumentError` and every exception raised by the callable propagate unchanged before store
  access; boot does not probe arity by invoking it.
- On return, require a `Ref`. Validate its shape, schema namespace, and positional wildcard rules before any store
  call. Non-Refs and forbidden wildcards raise `InvalidRefError`; unknown namespaces raise
  `UnknownNamespaceError` (for both Checker and Writer callers).
- **Schema-namespace check boundary for non-callable inputs:** non-callable `Ref`, `SubjectSet`, and `String`
  inputs skip schema-namespace validation in `writer.tuple`, `writer.delete`, `writer.delete_all`, and `writer.ref`
  (allowing orphaned-namespace deletion and letting `writer.write`/`writer.transact` return
  `Failure[:invalid_tuple, tuple, :unknown_namespace]`). All `Checker` entry points (`check`, `check_many`,
  `expand`, `lookup_objects`, and `checker.ref`) validate that coerced namespaces exist in `schema`
  (`UnknownNamespaceError`), and `SubjectSet` subjects in `check`/`check_many`/`lookup_objects` additionally
  require that the subject set's relation is a declared relation (`UnknownPermissionError`).
- Unmapped classes raise `InvalidRefError` naming the class and `refs` setting. There is no fallback to `to_s` or
  name-based method discovery.

### 4. Core gem: `gems/mankai-authz`

#### 4.1 Files

```text
gems/mankai-authz/
  mankai-authz.gemspec .rspec .rubocop.yml LICENSE README.md CHANGELOG.md
  .changie.yaml .changes/header.tpl.md .changes/unreleased/
  lib/mankai-authz.rb
  lib/mankai/authz.rb                    loader, errors/version requires, provider registration
  lib/mankai/authz/version.rb errors.rb
  lib/mankai/authz/ref.rb subject_set.rb tuple.rb refs.rb coerce.rb
  lib/mankai/authz/decision.rb tree.rb lookup.rb page.rb write_result.rb stat.rb limits.rb
  lib/mankai/authz/schema.rb
  lib/mankai/authz/schema/builder.rb expressions.rb relation.rb permission.rb
  lib/mankai/authz/schema/subject_type.rb validator.rb graph.rb
  lib/mankai/authz/budget.rb evaluation.rb evaluator.rb expander.rb lookuper.rb
  lib/mankai/authz/engine.rb checker.rb writer.rb
  lib/mankai/authz/stores/memory.rb
  lib/mankai/authz/action.rb instrumenter.rb provider_source.rb cli.rb
  lib/mankai/authz/testing.rb testing/store_examples.rb testing/store_contract.rb
  spec/...
```

Private file splits may be smaller if needed for lint, but public names stay fixed. There is no Store base class;
the contract, packaged RSpec shared examples, and Minitest contract module define backend behavior.

#### 4.2 Errors

All inherit `Mankai::Authz::Error < StandardError` and have actionable messages:

```text
ConfigurationError < Error
SchemaError < ConfigurationError
InvalidRefError < Error
UnknownNamespaceError < Error
UnknownPermissionError < Error
SnapshotIsolationError < Error
StorageFormatError < Error
```

`SnapshotIsolationError` names the required stable levels and actual/unknown joined isolation without leaking
application data, preserving any underlying driver error as `Exception#cause`. `StorageFormatError` identifies
table and primary id for a physically malformed row (preserving any underlying parse error as `Exception#cause`).
Neither is converted into a denial or verification finding.

#### 4.3 Public values

All are deeply frozen `Data.define` values with constructor validation (never `Struct.new`):

| Value | Fields and public behavior |
|---|---|
| `Ref` | `namespace`, `id`; `.parse`, `.wildcard`, `wildcard?`, `to_s` |
| `SubjectSet` | `namespace`, `id`, `relation`; `.parse`, `object`, `to_s` |
| `Tuple` | `object`, `relation`, `subject`, `expires_at`; `.parse(..., allow_wildcard: false)`, `key`, `live?`, `to_s` |
| `Decision` | `allowed`, `reason`; `.allow`, `.deny(symbol)`, `allowed?`, `denied?`; allow has nil reason |
| `Tree` | `kind`, `object`, `name`, `subjects`, `children`, three truncation Booleans; `to_h`, `to_text` exactly as 3.4 |
| `Lookup` | `ids`, `complete`, `next_after` |
| `Page` | `tuples`, `next_cursor` |
| `WriteResult` | `inserted`, `deleted`; inserted is validated deduplicated input count, deleted is actual rows removed |
| `Stat` | `namespace`, `relation`, `live`, `expired` |
| `Limits` | all settings in 4.12; validates Integer ranges once with `ConfigurationError` |

`Schema::Relation(name, subject_types)` and `Schema::Permission(name, expression)` are returned by `definition`.
Expression values returned through a permission are `Schema::Expressions::Ref(name)`, `Any(operands)`,
`All(operands)`, `ButNot(base, excluded)`, and `From(relation, name)`. All are deeply frozen value objects with
readers only; their YARD visibility is public because `definition` returns them, while graph construction and
validation internals remain private.

#### 4.4 Store contract

Stores expose exactly these operations and defaults, without text/domain coercion:

```ruby
snapshot { ... }
transaction { ... }
direct?(object, relation, subject, now, wildcard:)
subject_sets(object, relation, now, limit:)
subjects(object, relation, now, limit:)
memberships(subjects, now, limit:)
objects_with(namespace, relation, subjects, now, after:, limit:)
write(insert:, delete:, now:)
delete_all(object: nil, subject: nil, limit:)
read(now, namespace: nil, object: nil, relation: nil, subject: nil, expired: false, limit:, cursor: nil)
stats(now)
delete_expired(now, limit:)
```

Argument validation precedes every query/mutation and every empty fast return. Objects are non-wildcard Refs;
singular subjects are Ref or SubjectSet as appropriate; subject Arrays contain only those values. Namespaces and
relations are valid UTF-8 Strings, `now` is a Time normalized with `getutc` or equivalent, `after` is nil or a
valid id String, `wildcard`/`expired` are actual Booleans, insert/delete are Tuple Arrays, and every limit is a
positive Integer. Both/neither `delete_all` selectors, malformed cursor, missing block, nil required values, and
wrong types raise `ArgumentError`.

Returns and ordering:

| Operation | Result |
|---|---|
| `direct?` | Boolean only. Exact triple unless `wildcard: true` with an ordinary Ref, which adds exact `ns:*`; wildcard Ref and SubjectSet remain exact |
| `subject_sets` | SubjectSet Array, ordered by `(namespace,id,relation)` |
| `subjects` | Ref/SubjectSet Array ordered by `(namespace,id,subject_relation)` with plain relation `""` |
| `memberships` | Distinct SubjectSets for matched tuple object/relation, in binary key order; normalization follows 3.5 |
| `objects_with` | Distinct id Strings after exact-triple, namespace/relation, live, and binary `id > after` filters, in id order |
| `read` | Page in ascending insertion position, combining all non-nil filters with AND |
| `stats` | Stats ordered by `(namespace,relation)`, with one live/expired classification per row |
| `write` | WriteResult, deletes then inserts atomically, stable upsert position |
| `delete_all`, `delete_expired` | Actual Integer affected count |
| `snapshot`, `transaction` | Block value, including nil; exceptions propagate unchanged |

No match returns false, an empty Array, zero, or an empty Page with nil cursor, never a lone nil. Every limited
row read returns at most `limit` after deduplication, filtering, and global ordering. `memberships` and
`objects_with` use the normalized triple, per-chunk distinct/order, merge/dedupe/sort/global-limit rules in 3.5.

All authorization reads treat `expires_at <= now` as expired. `read(expired: true)` includes live and expired rows;
false is live-only. Raw `read` and `stats` apply no schema filter. `namespace` filters object namespace, `object`
filters exact object, `relation` composes with any filter, and `subject` uses the exact subject predicate in 3.1.
Conflicting filters return an empty Page.

`read` cursors are canonical positive decimal insertion positions matching `/\A[1-9][0-9]*\z/`; integers, zero,
signs, whitespace, leading zeroes, and other forms raise before storage access. Compare positions numerically
without machine-integer wrapping; a syntactically valid value above the backend's largest possible/assigned
position returns an empty Page rather than a driver overflow. Fetch `limit + 1` matches after `position > cursor`,
return at most `limit`, and set `next_cursor` to the last returned position only when the probe found another
match. Exactly `limit` total remaining rows yields nil cursor. Callers must retain `now`, expiry mode, and filters;
limit may change. A raw page has only page-local consistency, so multi-page stable exports hold one snapshot.

`write` receives deduplicated, key-sorted lists. Empty lists return zero counts without row access. Otherwise one
transaction performs every delete before every insert, including internal batches. Existing unique keys update
only expiry and preserve insertion position and `created_at`; new keys use UTC `now`. Delete-then-reinsert in a
later operation receives a new position. Store methods do no schema validation and database exceptions propagate.

One store `delete_all` call selects at most one batch in ascending insertion position and guarantees every selected
row is deleted by that batch through locks or serialization. An object selector matches every relation and subject
on exactly that object; subject selectors use 3.1's matrix. One `delete_expired` call selects at most `limit` rows
in `(expires_at,insertion_position)` order and repeats its expiry guard during delete. Renewed rows survive and are
not replaced in that call; return actual affected rows.

`Stores::Memory` uses object/relation and subject indexes guarded by one reentrant `Monitor`. Every public read and
mutation, including empty/no-op calls, synchronizes through it. `snapshot` holds it for the entire block; `write`
holds it across deletes and inserts; `transaction` holds it for the whole block and returns the block value
(an intentional principle-3 serialization trade-off documented in Risks). Nested public calls are reentrant. Memory
cannot roll back earlier mutations on exception or Writer Failure; its documentation must say so and direct
transactional requirements to SQL. Sequence comparisons are numeric after cursor validation.

#### 4.5 Evaluator, Expander and Lookuper

`Evaluator`, `Expander`, and `Lookuper` are private, stateless collaborators. Per-call mutable state is confined to
short-lived evaluation/discovery objects never shared across threads. `Evaluation` owns now, path, memo, and
per-check budget. Lookup discovery owns page budget and candidate metadata but never supplies authorization proof
to a final evaluation. Expression dispatch is explicit and centralized in each algorithm's implementation.

#### 4.6 Engine

```ruby
Mankai::Authz::Engine.new(
  schema:,
  store:,
  refs: {},
  limits: Limits.new,
  instrumenter: Instrumenter::NULL,
  clock: -> { Time.now.utc }
)
```

Validate schema, complete Store contract, refs, Limits, `instrument` support, and callable clock before any store
query; invalid collaborators raise `ConfigurationError`. At runtime, if `clock.call` returns a non-`Time` value,
raise `ConfigurationError` naming `clock`. Engine freezes itself, does not deep-freeze collaborators, and returns
the same frozen Checker and Writer readers each time. Provider, Sandbox, and plain Ruby all use this one wiring
point.

#### 4.7 Checker

```ruby
check(subject:, permission:, object:)                         # Decision
check_many(subject:, permission:, objects:)                   # {Ref => Decision}
expand(permission:, object:)                                  # Tree
lookup_objects(subject:, permission:, namespace:, after: nil) # Lookup
ref(value)                                                    # Ref or SubjectSet
```

Coercion and schema-name checks (accepting any declared relation or permission for `permission:`, and validating
declared namespaces in `checker.ref` as well as every query entry point) happen before snapshot and
instrumentation. Each nonempty public read has one clock and snapshot as defined in section 3. The empty
`check_many` fast path validates subject coercion (including subject namespace existence and
subject-set-is-relation) and permission-name type/syntax, performs no clock or snapshot access, and still emits
exactly one check event with `namespace: ""` and zero aggregates. Checker freezes itself.

#### 4.8 Writer

Public signatures:

| Method | Result |
|---|---|
| `tuple(object:, relation:, subject:, expires_at: nil)` | Tuple through Coerce, without schema validation on non-callable inputs |
| `write(*tuples)` | Success(WriteResult) or documented Failure |
| `delete(*tuples)` | Success(WriteResult) or documented Failure |
| `transact(insert: [], delete: [])` | Success(WriteResult) or documented Failure |
| `write_each(enumerable, batch_size: 500)` | Success totals or first validation Failure |
| `delete_all(object: nil, subject: nil)` | Success(WriteResult(inserted: 0, deleted: n)) |
| `delete_expired(limit: 1_000)` | Success(actual count) |
| `ref(value)` | Coerced Ref or SubjectSet (without schema namespace validation on non-callable inputs) |

`write`/`delete` flatten nested `Array` arguments incrementally, tracking active ancestor `Array#object_id`s and
enforcing a maximum nesting depth of `64` (raising `ArgumentError` immediately on cyclic or over-nested arrays such
as `a = []; a << a`), and stopping as soon as the raw leaf count reaches `max_write_size + 1`. `transact` requires
flat `Array` values for `insert:` and `delete:` (raising `ArgumentError` otherwise). Expected failures are
`Failure[:too_many_tuples, count]`, `Failure[:invalid_tuple, tuple, reason]`, and
`Failure[:conflicting_tuple, tuple]`:

- `count` in `:too_many_tuples` is `max_write_size + 1` when bounded flattening stops early on `write`/`delete`, or
  the exact raw `insert.size + delete.size` for flat `transact` Arrays.
- `tuple` in `:conflicting_tuple` is the first conflicting deduplicated insert `Tuple` in ascending binary
  `Tuple#key` order.

Malformed references raise `InvalidRefError`; bad call shape, cyclic/over-nested arrays, batch size outside
`1..max_write_size`, cleanup limit outside `1..100_000`, or both/neither bulk selectors raise `ArgumentError`.
Database, unique, deadlock, lock-timeout, serialization, and busy errors propagate unchanged.

For `write`, `delete`, and `transact`, processing order and instrumentation boundaries are exact:

1. Validate call shape (and for `write`/`delete`, flatten nested `Array`s bounded by `max_write_size + 1`,
   cycle-checked and depth-capped at `64`; invalid shape raises `ArgumentError` pre-instrumentation with no event
   or clock read). Count raw insert and delete inputs before parsing or deduplication; if the count exceeds
   `max_write_size`, emit one `mankai.authz.write` event with `inserted: 0, deleted: 0, failure: :too_many_tuples`
   and return `Failure[:too_many_tuples, count]` without parsing, reading the clock, or accessing storage.
2. Parse/coerce every input **before** instrumentation and clock reading. Any malformed input raises
   `InvalidRefError` (emitting no event and reading no clock) before any earlier schema `Failure` can be returned.
3. Enter `instrumenter.instrument(:write, ...)` and obtain the public call's one UTC instant `now` from `clock`
   (or skip storage on empty `write()`/`delete()`/`transact()`, returning zero `Success` with one write event).
4. Validate inserts in original order: run `schema.validate_tuple` first, then expiry; schema-invalid and expired
   returns the schema reason, otherwise `expires_at <= now` returns `:already_expired`.
5. Collapse duplicate insert keys keeping the last expiry, after every raw insert passed validation. Detect any
   key present in both deduplicated inserts and deletes and return `Failure[:conflicting_tuple, tuple]` for the
   first conflicting insert in binary `Tuple#key` order.
6. Sort both lists by `Tuple#key` and make exactly one `store.write` call. Empty `write()`/`delete()`/`transact()`
   returns zero `Success` without store access.

Deletes skip schema validation so orphaned rows remain removable. Store write applies deletes before inserts in
one transaction, including internal 500-row SQL batches. Inserted count is deduplicated input count, not affected
rows. A Writer Failure does not roll back a joined application transaction.

`write_each` validates `enumerable.respond_to?(:each)` and `batch_size` (`1..max_write_size`) **before**
instrumentation or touching the enumerable (raising `ArgumentError` with no event or clock read). Once inside
instrumentation, it reads `now` once and consumes one batch lazily at a time. Each batch follows `transact`'s
parsing, validation, and one-store-write rules; because batch enumeration is lazy, a malformed tuple in batch `k`
raises `InvalidRefError` inside instrumentation (emitting the write exception event with `exception_class` before
re-raising). Outside an application transaction, each batch commits before the next is enumerated; earlier batches
remain after a later Failure. Inside one, batches join it and a Failure alone does not roll them back.
Documentation shows the partial-commit hazard, all-or-nothing rollback pattern, idempotent rerun, and
recommendation to run large backfills outside request transactions. One clock reading and one write event cover the
whole public call; Failure events report zero counts even if earlier batches committed.

`delete_all` validates its selector before transaction or event, then wraps the entire batch loop in one outer
`store.transaction`. Each call uses `limit: delete_batch_size`; stop only when actual deleted count is less than
the limit. Exact multiples require a final empty/short probe. The selected-equals-deleted Store guarantee makes
this safe. All batches commit together outside an application transaction, join one when present, and total actual
deletions. This operation does not read the clock.

`delete_expired` validates `limit` (`1..100_000`) pre-instrumentation, then inside instrumentation obtains `now`
once and makes one store cleanup call, returning actual affected rows without backfilling renewed selections.
Scheduled callers invoke it again for later batches. Writer and Store never internally retry transient write
errors; documentation may retry only a complete idempotent application transaction.

#### 4.9 Decision and policies

Policies are application-owned plain components returning Decisions. The gem has no policy registry, base class,
name lookup, fallback, or exception conversion. `Decision.deny` requires a Symbol. A wrong policy result or policy
exception remains an application error.

#### 4.10 Action helper

`Mankai::Authz::Action#require_allowed!(decision, deny_as: :forbidden)` accepts only Decision and `:forbidden` or
`:not_found`, validating both even for an allowed Decision. Invalid input raises `ArgumentError` before halt.
Allowed returns nil. Denied invokes protected `halt` with implicit receiver and status 403 or 404. It never puts a
reason in the body and never rescues halt or application exceptions.

#### 4.11 Instrumentation

`Instrumenter` declares `EVENTS = %i[check expand lookup write].freeze` (matching `tools/principles/` event
extraction and 1:1 README parity). `Instrumenter.new(bus)` registers `mankai.authz.check`, `.expand`, `.lookup`,
and `.write` up front under an instance `Mutex` (without exposing bare mutable `@registered` via `attr_reader`).
`Instrumenter#instrument(event, payload = {}) { |final_payload| ... }` times `yield` directly with
`Process.clock_gettime(Process::CLOCK_MONOTONIC)` and publishes to `bus` **after** `yield` completes (and once in
`rescue StandardError` with `exception_class: error.class.name` before re-raising), avoiding double-publication on
subscriber exceptions and requiring zero `Lint/RescueException` disables. `Instrumenter::NULL` returns the block
result without a bus, registration, or payload allocation. The provider resolves the bus in `prepare` (when
`notifications_key` exists in `target`); absence selects `Instrumenter::NULL` without a container error.

Every operation measures non-negative milliseconds with `Process::CLOCK_MONOTONIC`. Exact success key sets and
values are:

| Event | Exact keys | Result fields |
|---|---|---|
| check | `namespace`, `permission`, `count`, `allowed`, `reasons`, `time` | `count` checked objects, `allowed` allowed Decisions, reason-Symbol counts; `allowed + reasons.values.sum == count` |
| expand | `namespace`, `permission`, `time` | Requested object namespace and permission Strings |
| lookup | `namespace`, `permission`, `count`, `complete`, `time` | `count == ids.length`, Boolean page completeness |
| write | `inserted`, `deleted`, `failure`, `time` | Whole-operation totals; nil failure on success |

An empty `check_many` event uses `namespace: ""`, the normalized permission String, `count: 0`, `allowed: 0`, and
`reasons: {}`. One public call emits one event, not one per object, candidate, or batch. Expected Writer Failure
(including `:too_many_tuples`) emits zero inserted/deleted and the Failure's first Symbol, with no exception key,
then returns the original result.

On a raised `StandardError` during an instrumented operation (including lazy batch-`k` `InvalidRefError` inside
`write_each`), publish the event's normal keys plus `exception_class`, then re-raise the same exception. Unresolved
result fields are nil; failure remains nil. `exception_class` is only the class-name String. Never include
exception object/message/backtrace, SQL, ids, Refs, SubjectSets, Tuples, domain objects, raw cache keys, or an
`exception`/`message` key. Pre-instrumentation argument coercion, parsing (such as step-2 `InvalidRefError` in
`write`/`delete`/`transact`), schema-name checks, and pre-operation argument validation happen before
instrumentation and publish nothing on failure.

#### 4.12 Provider and CLI

**Provider settings and lifecycle.** Register provider source `:authz` in group `:mankai_authz`, implementing all
three `prepare`, `start`, and `stop` hooks (`Mankai/ProviderLifecycle`):

| Setting | Default and accepted value |
|---|---|
| `schema` | Required Schema |
| `store` | `:memory`; full Store object or factory responding to `call(container)` |
| `refs` | `{}`; Module keys to namespace Strings or callables |
| `max_depth` | `8`; Integer `1..32` |
| `max_tuples_per_check` | `10_000`; Integer `100..1_000_000` |
| `max_tuples_per_lookup` | `100_000`; Integer `1_000..10_000_000` |
| `max_lookup_results` | `1_000`; Integer `1..100_000` |
| `max_lookup_candidates` | `2_000`; Integer `100..1_000_000` |
| `max_write_size` | `1_000`; Integer `1..100_000` |
| `delete_batch_size` | `1_000`; Integer `1..100_000` |
| `expand_children_limit` | `100`; Integer `1..10_000` |
| `notifications_key` | `"notifications"`; nonempty String |
| `clock` | `-> { Time.now.utc }`; callable returning Time |

- **`prepare`** validates `notifications_key` and constructs `@instrumenter` (registering the four `mankai.authz.*`
  events up front when `target.key?(notifications_key)`, or selecting `Instrumenter::NULL` when absent), with zero
  store, DB, or thread work. This allows apps and other providers to subscribe to `mankai.authz.*` during
  `Hanami.prepare` before `start`.
- **`start`** validates every setting before registering any component (checking `:memory`, then an object
  implementing the full Store contract, then a factory; any other Symbol/String/object, or invalid factory result,
  raises `ConfigurationError` naming `store`; never substituting memory for invalid configuration; checking
  callable refs without invocation; naming invalid settings for schema, refs, limits, notifications key, or clock).
  `start` only constructs store, `Refs`, `Limits`, `@instrumenter || build_instrumenter`, and `Engine`. It performs
  no store inspection/query, migration, connection test, thread, or background work, and is retry-safe if a factory
  raises partway through. With `namespace: true`, it registers relative `engine`, `checker`, `writer`, `store`, and
  `schema`, producing the five `authz.*` keys.
- **`stop`** explicitly returns `nil` (idempotent) and never closes/disconnects the store or app-owned gateway.
  When a slice provider shares the app's store (`config.store = Hanami.app["authz.store"]`), stopping the slice
  leaves the shared app store intact. App and slice providers remain independent, and booting a subset of slices
  with `HANAMI_SLICES=<slice>` works cleanly without requiring unloaded slices. Schema, refs, limits, and store
  changes require full application restart; provider restart is not code reloading.

**Direct CLI discovery.** Core entry requires ignored `cli.rb` only when
`Hanami::CLI::Commands::App::Command` is already defined. That file directly registers `check`, `expand`,
`tuples`, `doctor`, `verify`, and `cleanup` with `Hanami::CLI.register "authz"`; it has no mutable installer
registry and no SQL reference. SQL requires core, then conditionally loads ignored `sql/cli.rb` and directly
registers `install` under the same prefix. Repeated requires do not duplicate commands. Ordinary runtime requires
load neither CLI file. Core-only CLI has six commands and reports install as unknown; both gems have seven. CLI
commands use a small stream helper (`out`/`stdout` and `err`/`stderr`, falling back to `$stdout`/`$stderr`,
matching `mankai-sockets/lib/mankai/sockets/cli.rb`) for compatibility with both Hanami 3.0 and 3.1.

Exact syntax:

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

`--provider` defaults to `authz`; `--slice` selects `app.slices[name.to_sym]`, otherwise app. Start only the
selected provider and resolve only Checker for check/expand, Store for tuples, Store+Schema for doctor,
Store+Schema plus Writer only for verify --fix, and Writer for cleanup. Core commands reject `--table`. Install
uses only `app.root` and Migration, never starts a provider or connects to a database, and rejects provider/slice.

Tuples and verify limits are base-10 Integers `1..100_000`, defaulting to 100 and 1,000 respectively. Tuples
`--all` uses the selected limit as page size until nil cursor. Cleanup's limit is the total requested count,
default 10,000, processed through public cleanup calls of at most 1,000 until the requested count or a short batch.
Validate numeric syntax/range, formats, applicability, and combinations before app/provider work where possible.

Only `tuples --subject` may parse wildcard text. Every other reference position uses ordinary non-wildcard
coercion. Check and expand delegate to Checker without adding a second clock/snapshot. Single-page and `--all`
tuples each obtain one `now` and one Store snapshot around all reads/probes/output. Doctor uses one `now` and
snapshot for stats and raw pages needed for unknown findings: an unknown object namespace, an absent
relation/permission name, or a tuple stored on a permission. Read-only verify uses one `now` and one snapshot
across all `expired: true` pages and output. For verify --fix, decode each page completely before deleting any
finding from that page through Writer, splitting its findings into batches no larger than `max_write_size`; a
malformed row aborts that page before any of its findings are deleted. Only well-formed schema-disallowed rows are
findings.

Successful output and domain statuses:

| Command | Stdout and exit |
|---|---|
| check | `allowed` exit 0, or `denied (<reason>)` exit 1 |
| expand | `Tree#to_text`, or pretty JSON from `to_h`; exit 0 |
| tuples | Tuple text plus ` expires=<ISO8601 UTC>` when present; JSONL exactly `tuple` and `expires_at` keys; exit 0 including empty |
| doctor | `namespace`, `relation`, `live`, `expired` table, unknown findings, and empty-table backfill hint; exit 1 for empty whole table or unknown tuples, otherwise 0 |
| verify | `<reason>: <count>` and at most 10 examples per reason; --fix adds `deleted <n>`; exit 1 whenever this run found invalid rows, otherwise 0 |
| cleanup | `deleted <n>`; exit 0 including zero |
| install | Migration path and ``Run `hanami db migrate` to create the table.``; repeated install preserves bytes and exits 0 |

Doctor enumerates declared relations (via `Schema#relation_keys`) to include every declared relation; a zero-count
declared relation is information, not failure. Clean verify prints no findings and prints `deleted 0` only with
`--fix`. Every call path explicitly exits 0, 1, or 2; success goes to stdout and diagnostics to stderr.

Error classification is complete:

| Condition | Handling |
|---|---|
| Missing argument, unknown/inapplicable option, malformed/range numeric, bad format/combination | One `error: ` line, exit 2 before work where possible |
| InvalidRefError, UnknownNamespaceError, UnknownPermissionError, forbidden wildcard | One `error: ` line, exit 2, no mutation |
| Missing provider/component, provider-start ConfigurationError, app/slice load error, any other ConfigurationError including install table | One `error: ` line, exit 2; never fall back to another provider/container |
| Store/driver error, SnapshotIsolationError, StorageFormatError, installer filesystem/render error after valid table, other StandardError | One newline-normalized operational `error: ` line with class/one-line message as appropriate, exit 1; no success/domain output or backtrace |
| Expected Writer Failure during verify --fix | Operational error, exit 1; do not claim successful fix |
| SystemExit, Interrupt, and other non-StandardError exceptions | Not swallowed |

Core achieves this classification without requiring Sequel or SQL constants. Unit CLI specs run in the Hanami-free
root bundle with lightweight CLI stubs, while real subprocess smoke tests run through `examples/demo_app` (which
bundles `hanami` and `hanami-cli`) and against isolated installed gem packages for discovery, allowed/denied check,
invalid numeric input, and idempotent install.

#### 4.13 Public API

Public core API consists only of:

- `Mankai::Authz`, its version, and every error in 4.2;
- Schema.define and the Schema query methods in 3.2;
- values and methods in 4.3;
- Engine, Checker, Writer, Stores::Memory, Action, Instrumenter (`EVENTS`, `new`, `instrument`, `NULL`), ProviderSource settings;
- Testing entry points in 4.14.

Everything else, including Coerce, evaluators, discovery internals, CLI classes, and schema graph internals, is
private API.

#### 4.14 Testing helpers

Explicit loading is mandatory:

- `require "mankai/authz/testing"` defines Sandbox, Matchers, and Assertions without requiring RSpec or Minitest.
- `require "mankai/authz/testing/store_examples"` is the only way to register RSpec `"a mankai-authz store"`.
- `require "mankai/authz/testing/store_contract"` defines `Mankai::Authz::Testing::StoreContract`, a Minitest
  contract module covering the complete Store contract with zero RSpec dependency (matching `mankai-cache` and
  `mankai-jobs`, principle 16).
- Core loads none of these. Child-process specs prove framework independence and no implicit shared-example
  registration.

`Sandbox.new(schema:, tuples:, refs: {}, clock: nil)` creates a fresh memory store and real Engine. It exposes
checker/writer and may expose store. Fixture Strings parse with wildcard subjects enabled, then pass through real
Writer validation. Malformed fixtures raise InvalidRefError; schema-invalid fixtures raise ArgumentError naming
fixture and reason rather than returning partial state. Sandboxes share no state.

`Testing::Matchers` provides plain factory methods `permit(subject, permission, object)`, `be_allowed`, and
`be_denied(reason = nil)` for inclusion by the host RSpec configuration. Permit performs a real check and supports
negation; failures include actual reason/allow, requested values, and full text expansion. Decision matchers check
exact state/reason; non-Symbol expected reason raises ArgumentError. Checker/expansion exceptions propagate.

`Testing::Assertions` provides `assert_permitted` and `refute_permitted`, increments Minitest assertions, and on
failure raises Minitest::Assertion with the same diagnostics without depending on RSpec or swallowing errors.

Shared examples (`store_examples.rb`) and Minitest `StoreContract` (`store_contract.rb`) cover the entire Store
contract. Host specs define `store` (`let(:store)` in RSpec / `def store` in Minitest) as fresh empty storage and
`new_store` (`let(:new_store)` in RSpec / `def new_store` in Minitest) as a lambda returning another handle to the
same storage. Values are database-independent; adapter-specific physical corruption and query counts stay in backend
specs. Concurrency uses Queue objects or explicit latches at read/write/commit boundaries, never sleeps, and
distinguishes serialized writers from committed MVCC writers.

#### 4.15 Core README contents

The README places the globally-unique-ids warning before Install and covers installation, both requires/groups,
all provider settings/defaults/ranges, five keys, stop/restart semantics, schema and graph rules, references,
writes and rollback, actions, paging, expansion, policies, cleanup, limits/cost, stable isolation and transaction
cost, slices, testing, plain Ruby, custom stores, id-free events, complete CLI syntax/statuses, and the Life cycle
chapter in section 6. `authz.store` is for storage integration and reads; applications mutate through
`authz.writer`.

#### 4.16 Exact edge rules

- Permission/relation/namespace edge arguments accept Symbol or String and become validated Strings. Reference
  arguments accept values, exact text, or mapped domain objects only through Coerce.
- Wildcard text is never enabled for request-facing Writer/Checker calls. Public grants use `Ref.wildcard` in a
  Tuple or `writer.tuple`; Sandbox fixtures and the single CLI subject filter are the only textual opt-ins.
- Ref and SubjectSet constructors accept positional and keyword Data forms; Tuple.new is keyword-based and accepts
  only value objects for object/subject.
- `Limits.new(**overrides)` uses 4.12's ranges and names invalid settings in ConfigurationError.
- Checker after-cursor validation and check_many ordering follow sections 3.5 and 3.3 respectively. No cursor is
  synthesized when a first-candidate budget stop has an original nil cursor, and an original non-nil cursor is
  returned unchanged.
- Store raw reads and stats do not apply schema filtering. Engine reads ignore only well-formed schema-disallowed
  rows; SQL physical malformation is not silently converted into such a row.

#### 4.17 Algorithm ownership map

This section adds no behavior and prevents accidental duplicate implementations:

| Behavior | Sole normative definition |
|---|---|
| Encoding, wildcards, subject deletion predicates, expiry | 3.1 |
| Tuple validation and static Tarjan/SCC validation | 3.2 |
| Check truth tables, depth/cycle/memo order, budget, check_many | 3.3 |
| Tree shape, static skeleton, read/list truncation, rendering | 3.4 |
| Normalized chunks, discovery SCCs, frontier, independent checks, cursors | 3.5 |
| Store values, argument contracts, raw cursors, memory synchronization | 4.4 |
| Writer validation/transaction/event boundaries | 4.8 and 4.11 |
| SQL isolation, collation, locking and physical corruption | 5.2–5.5 |

### 5. SQL gem: `gems/mankai-authz-sql`

#### 5.1 Files and public API

```text
gems/mankai-authz-sql/
  mankai-authz-sql.gemspec .rspec .rubocop.yml LICENSE README.md CHANGELOG.md
  .changie.yaml .changes/header.tpl.md .changes/unreleased/
  lib/mankai-authz-sql.rb
  lib/mankai/authz/sql.rb                 loader, hanami_diagnostics ignore, and SQL.store
  lib/mankai/authz/sql/version.rb store.rb rows.rb migration.rb cli.rb
  lib/mankai/authz/sql/diagnostics.rb hanami_diagnostics.rb
  lib/mankai/authz/sql/templates/create_authz_tuples.rb.erb
  bench/data.rb bench/run.rb              not packaged
  spec/...
```

Exactly this SQL surface is public:

- `Mankai::Authz::SQL` and `.store(gateway: "db.gateway", table: :authz_tuples, logger_key: "logger")`;
- `SQL::Store.new(db:, table: :authz_tuples)` and the Store contract methods;
- `SQL::Migration.render(table: :authz_tuples, migration_dsl: "ROM::SQL")`;
- `SQL::Migration.install(root:, out: $stdout, table: :authz_tuples, now: Time.now.utc)`;
- `SQL::Migration.apply(db, direction = :up, table: :authz_tuples)`;
- SQL version plus inherited public errors and values.

`SQL.database`, row conversion, CLI classes, diagnostics (`Diagnostics::MissingTables`, `hanami_diagnostics.rb`),
and template internals are private. `Store.new` strictly validates `table` as a `Symbol` or
`Sequel::SQL::QualifiedIdentifier` with valid identifier components (raising `ConfigurationError` otherwise);
`Migration` table is a validated simple name. Plain Sequel use applies Migration, constructs Store, and passes it
to Engine without loading Hanami or CLI. `mankai-authz-sql.gemspec` declares
`spec.metadata["hanami_diagnostics"] = "lib/mankai/authz/sql/hanami_diagnostics.rb"` (Zeitwerk-ignored in
`sql.rb`), registering `Mankai::Authz::SQL::Diagnostics::MissingTables` matching missing `authz_tuples` (or custom
table) errors across SQLite, PostgreSQL, MySQL, and MariaDB with remediation hints (`hanami authz install`,
`hanami db migrate`), verified by `spec/unit/mankai/authz/sql/diagnostics_spec.rb` (principle 20).

The factory resolves a container key, ROM gateway, or `Sequel::Database` and returns a callable that builds `Store`
on that exact db/table. On SQLite without an after-connect busy handler, `SQL.store` resolves `logger_key` when
present in the container and logs a structured warning (`Hanami::UniversalLogger`-compatible kwargs tagged
`"mankai-authz-sql"` with stdlib `Logger` fallback, or `$stderr.write(...)` when no logger is available — never
`Kernel#warn`, per `Mankai/NoKernelWarn` and `Mankai/StructuredLogging`, matching live `mankai-cache-sql`); the
connection is never replaced or mutated to hide the missing setting.

#### 5.2 Table, exact collations and Migration

The template creates big integer primary key `id`; four identifier-name columns `object_namespace`, `relation`,
`subject_namespace`, `subject_relation` (default `""`, not NULL, **`size: 64`**); two key columns `object_key` and
`subject_key` (not NULL, **`size: 255`**); nullable `expires_at`; and non-null `created_at`. Index names derive
from table:

- `<table>_key`: unique `(object_namespace,object_key,relation,subject_namespace,subject_key,subject_relation)`;
- `<table>_by_subject`: `(subject_namespace,subject_key,subject_relation,object_namespace,relation,object_key)`;
- `<table>_expires_at`: `(expires_at,id)`.

Explicit column sizes (`64` for the four strictly ASCII `/\A[a-z][a-z0-9_]{0,63}\z/` name columns and `255` for the
two key columns) are mandatory: Sequel's default `String` is `VARCHAR(255)`, which under `utf8mb4` would make the
six-column composite index `6 × 255 × 4 = 6,120 bytes > 3,072 bytes` and fail immediately with `ER_TOO_LONG_KEY`
on MySQL 8 and MariaDB. On MySQL and MariaDB, using `CHARACTER SET ascii` on the four ASCII name columns (which
Sequel emits via explicit type `"varchar(64) CHARACTER SET ascii"` with `collate:` — never `charset: "ascii"` on a
column, which Sequel 5 silently ignores, causing `ERROR 1253`, and zero `Sequel.lit`) and `CHARACTER SET utf8mb4`
with the adapter's byte-exact `NO PAD` collation for `object_key` and `subject_key` reduces the composite index
key to `(4 × 64 × 1) + (2 × 255 × 4) = 2,296 bytes` (well under 3,072 bytes even with overhead), while preserving
exact byte comparison across every column:

| Adapter | Required selection |
|---|---|
| MySQL | `column :..., "varchar(64) CHARACTER SET ascii", null: false, collate: "ascii_bin"` on the 4 name columns; `utf8mb4` / `utf8mb4_0900_bin` (`NO PAD`) on `object_key`, `subject_key` (`size: 255`); table charset `utf8mb4` |
| MariaDB | `column :..., "varchar(64) CHARACTER SET ascii", null: false, collate: "ascii_nopad_bin"` on the 4 name columns; `utf8mb4` / `utf8mb4_nopad_bin` (`NO PAD`) on `object_key`, `subject_key` (`size: 255`); select via `mariadb?`, never treating MariaDB as MySQL |
| PostgreSQL | `collate: :C` (Symbol `:C` — Sequel emits unquoted `C` for String `"C"`, which PostgreSQL rejects as lowercase `c`) on all 6 text columns (`size: 64` for names, `size: 255` for keys) |
| SQLite | `BINARY` (`collate: :binary`) on all 6 text columns (`size: 64` for names, `size: 255` for keys) |

MySQL-family DDL also includes `ENGINE=InnoDB` explicitly; server defaults are never relied on. Existing or custom
MySQL-family tables must satisfy the InnoDB prerequisite in 5.4.

No case-insensitive, locale-dependent, or Unicode-normalizing collation is permitted. On `object_key` and
`subject_key`, `NO PAD` byte-exact collations (`utf8mb4_0900_bin` on MySQL, `utf8mb4_nopad_bin` on MariaDB, `"C"`
on PostgreSQL, `BINARY` on SQLite) are mandatory so composed vs decomposed, upper/lower case, and trailing-space
key pairs coexist under unique keys and remain distinct in exact raw SQL SELECTs and binary ordering. (Note: on
MySQL 8, `ascii_bin` on the four strictly space-free `/\A[a-z][a-z0-9_]{0,63}\z/` name columns is `PAD SPACE` — an
intentional InnoDB 3,072-byte composite index trade-off since MySQL 8 has no `ascii_0900_bin`, while MariaDB uses
`ascii_nopad_bin`; raw-SQL trailing-space uniqueness fixtures therefore target `object_key` and `subject_key`.)
Store-level distinction examples use only valid case and composition pairs. The trailing-space fixtures exercise
the database collation only; any Store operation that decodes such a malformed row raises `StorageFormatError`
instead of returning it.

`render` validates `table` against `/\A[a-z][a-z0-9_]*\z/`, derived index names `<= 63` characters, and
`migration_dsl` against `ALLOWED_DSLS = %w[ROM::SQL Sequel].freeze` (raising `ConfigurationError` otherwise)
before ERB rendering, and includes a header comment marking the generated migration as app-owned and editable.
`install` writes one migration into app root, reports an existing file without replacing it, and prints the
migration next step. It does not boot a provider or connect. `apply` builds and applies `Sequel.migration` directly
in Ruby (never calling `eval`, per `Mankai/NoUnsafeEval`, sharing column/collation/index definitions with `render`
and asserting parity in `migration_spec.rb`), supports up/down, and leaves qualified runtime Store tables
application-owned.

#### 5.3 Rows, UTC and physical format errors

Validate every input String's encoding before SELECT or mutation; invalid input raises `ArgumentError` and is never
scrubbed or repaired. Convert supplied `now`, new `created_at`, and `expires_at` to UTC whole seconds and **bind
all outbound timestamps as formatted UTC strings** (`t.getutc.strftime("%Y-%m-%d %H:%M:%S")`). Binding formatted
UTC wall-clock strings rather than raw Ruby `Time` objects solves three adapter hazards simultaneously:

1. it completely bypasses `Sequel.database_timezone` conversion (binding a `Time` when an app sets
   `Sequel.database_timezone = :local` under a non-UTC `TZ` silently shifts timestamps by the local offset);
2. because every stored `expires_at` has whole-second UTC precision (`E`), flooring `now` to whole UTC seconds
   (`E > now ⟺ E > floor(now)` and `E <= now ⟺ E <= floor(now)`) prevents MySQL/MariaDB `DATETIME(0)` round-up
   of sub-second `.500+` values; and
3. on SQLite it guarantees uniform whole-second `TEXT` formatting without `.000000` fractional suffix drift.

Row conversion accepts String and Time-like driver values and rebuilds calendar fields with `Time.utc(...)` or an
equivalent zone-independent operation. Never assign `ENV["TZ"]` or Sequel application/database/typecast timezone
globals (including in `spec/support/database.rb`). Timezone tests run in a subprocess or save/restore every
touched process setting (including `Sequel.database_timezone = :local` with a non-UTC `TZ`) and cover both driver
value classes.

Physical row decoding is distinct from schema validation. Invalid UTF-8, wrong physical types or required NULLs,
invalid reference grammar (including leading or trailing whitespace), inconsistent plain/wildcard/set encoding, and
unparseable timestamps raise public `StorageFormatError` naming table and primary `id` (preserving any underlying
parse error as `cause`). On `SELECT DISTINCT` or covering reads (`memberships`, `objects_with`, `subjects`,
`subject_sets`) that do not select `id` on the hot path, a rare decode failure performs a targeted error-path
`MIN(id)` query matching the malformed column value(s) before raising `StorageFormatError`. Do not substitute
replacement values. A row that decodes to a well-formed Tuple is then eligible for `schema.validate_tuple`; its
unknown/disallowed schema parts are verify findings, not storage corruption. Verify --fix deletes only the latter
through Writer.

Reconciliation docs require backup, inspection of the identified row, deliberate app-owned SQL repair or deletion,
and a rerun of read-only verify. Cleanup and verify --fix are not corruption-repair tools.

#### 5.4 Reads, writes, locks and snapshots

SQL implements 4.4 with **zero `Sequel.lit` calls** (`Mankai/NoSequelLit` — use structured Sequel DSL helpers such
as `Sequel.function`, `Sequel.case`, `:collate` options, `Sequel[:col]`, and `db.fetch` with bound parameters):

- Live predicates are `(expires_at IS NULL OR expires_at > floored_now)` with bound formatted whole-second UTC
  values; `expired: true` omits only the live filter. Direct uses one `SELECT 1 ... LIMIT 1` for exact and eligible
  wildcard alternatives.
- Normalized subject chunks use one query per at most 500 triples, per-chunk distinct logical results and order,
  then merge/dedupe/sort/global limit. Grouping each chunk's triples by `(subject_namespace, subject_relation)`
  into `OR`-joined `(subject_namespace = ? AND subject_relation = ? AND subject_key IN (...))` predicates keeps
  the query plan cleanly index-backed on SQLite (where row-value `IN` can otherwise degrade to a scan) as well as
  PostgreSQL and MySQL/MariaDB. Empty input performs no tuple SELECT. `objects_with` applies binary
  `object_key > after` before per-chunk and merged limits and never treats `after` numerically.
- `read` validates canonical positive decimal cursors; if `cursor.to_i >= (1 << 63) - 1`, it returns an empty
  `Page` immediately in Ruby without binding an out-of-range integer to `WHERE id > ?` (avoiding
  `PG::NumericValueOutOfRange` / `RangeError`). Otherwise it runs numeric primary-key
  `id > cursor ORDER BY id LIMIT limit+1`. `stats` is one grouped query with explicit binary order and conditional
  `Sequel.case` live/expired counts coerced with `.to_i` (so MySQL/PostgreSQL `BigDecimal` sums become `Integer`).
- `write` deletes by unique key, then upserts in batches of at most 500 inside one transaction (using Sequel's
  `on_duplicate_key_update(:expires_at)` on MySQL/MariaDB as in `mankai-cache-sql`, `insert_conflict` on
  PostgreSQL/SQLite). Inserts set formatted UTC `now`; conflict updates change only `expires_at` using the
  excluded/new value, never `id` or `created_at`. Inserted count is deduplicated input count.
- Each `delete_all` call opens/joins a transaction. Server adapters select matching ids with the complete
  predicate, `ORDER BY id`, `LIMIT`, and `FOR UPDATE`, then delete by those ids AND the same full predicate. The
  Writer outer transaction retains locks through the final exhaustion probe. Standalone SQLite uses
  `BEGIN IMMEDIATE` instead of row locks. Return actual affected rows, guaranteeing selected-equals-deleted.
- `delete_expired` selects ids by `expires_at,id` with the expired predicate (`expires_at IS NOT NULL AND
  expires_at <= floored_now`) and limit, locks on servers or uses an immediate SQLite transaction, and deletes by
  ids AND the same guard. A renewal committed before selection or the repeated guard survives; a permanent or later
  expiry fails the guard. If cleanup locks and deletes first, a later Writer renewal is a new upsert and MAY insert
  a fresh row with a new insertion position and `created_at`, which survives as the later write. Cleanup never
  backfills or replaces rows and reports only its own affected deletions.

A store-owned SQLite write transaction, including read-then-write deletes, uses immediate mode. A joined deferred
SQLite application transaction cannot be upgraded; docs require beginning immediate before its first statement
when it will mutate authz tuples. Busy errors propagate without hidden retry.

**Storage prerequisites.** On MySQL-family adapters, the Store verifies `ENGINE=InnoDB` lazily once per `Store`
instance (guarded by an instance `Mutex`, never class/global state) before its first tuple-accessing SELECT or
mutation, querying `INFORMATION_SCHEMA.TABLES` with bound table name and `TABLE_SCHEMA = DATABASE()` for
unqualified tables (or the explicit bound schema name for qualified `Sequel[:schema][:table]`) using positional
`.select_map(Sequel[:ENGINE])` (avoiding case-sensitive Hash key differences across drivers) and requiring exactly
one row with `"InnoDB"`. A missing, ambiguous, or non-InnoDB table raises `ConfigurationError` before tuple access
(and does not mark the Store verified). Provider start performs no query, and documented empty/no-op fast paths
(empty normalized subject lists, empty write lists, conflicting read filters, and out-of-int64-range cursors)
return before both metadata and tuple queries. Metadata probes appear in physical query logs and benchmark
accounting, never in logical tuple-budget arithmetic.

**Stable snapshots.** `snapshot` branches on `db.in_transaction?` **first** (because Sequel ignores `isolation:`
options when joining an already-open transaction): when `db.in_transaction?` is false, it opens a store-owned
transaction at the required isolation level; when true, it runs the joined-snapshot isolation probe on the same
connection before yielding. Store-owned and joined transactions use this adapter matrix:

| Adapter | Store-owned snapshot (`!db.in_transaction?`) | Joined snapshot proof (`db.in_transaction?`) before the first tuple SELECT |
|---|---|---|
| PostgreSQL | `db.transaction(isolation: :repeatable)` (`REPEATABLE READ` or `SERIALIZABLE`) | `Sequel.function(:current_setting, "transaction_isolation")` is exactly `repeatable read` or `serializable` |
| MySQL/MariaDB | `db.transaction(isolation: :repeatable)` (`REPEATABLE READ` only) | `INFORMATION_SCHEMA.INNODB_TRX` queried with `Sequel[:TRX_MYSQL_THREAD_ID] => Sequel.function(:CONNECTION_ID)` and positional `.select_map(Sequel[:TRX_ISOLATION_LEVEL])` returns exactly one row `"REPEATABLE READ"` |
| SQLite | Stable read transaction (`db.transaction`) | `db.fetch("PRAGMA read_uncommitted").single_value` returns Integer 0 |

For MySQL/MariaDB, the InnoDB row must describe the actual open transaction. Session/default variables are not
proof: one-transaction settings and later session changes can disagree with them. Missing or ambiguous rows,
transactions that have not yet accessed InnoDB, unsupported transaction metadata, and metadata access-denied errors
(strictly MySQL/MariaDB numeric error codes `1227`, `1142`, and `1044`, extracted from
`exception.wrapped_exception` by checking both `#error_code` for `Trilogy::Error` and `#error_number` for `mysql2`
— never broad `Sequel::DatabaseError`, so connection drops, timeouts, and network errors propagate unchanged)
raise `SnapshotIsolationError` (preserving `cause`). The app role needs the metadata privilege (normally `PROCESS`)
and an InnoDB access before a joined authorization snapshot; without them, joined snapshots are unsupported while
store-owned `REPEATABLE READ` snapshots remain available. Joined `SERIALIZABLE` is rejected, so plain SELECTs never
become shared-lock reads. For SQLite, both owned and joined snapshots require the zero pragma; enabled or
undeterminable values raise `SnapshotIsolationError` without mutating the connection.

Every weak or unknown joined isolation, including `READ COMMITTED`, raises `SnapshotIsolationError` before an
authorization SELECT. Authorization reads remain ordinary non-locking SELECTs at every accepted level. Never
borrow, open, or switch to another connection to avoid these checks.

Write-only `transaction` may join an application transaction at another isolation level, but a subsequent
authorization snapshot inside it still fails closed. Joined snapshots see the application's uncommitted domain and
tuple writes on that same connection; other handles do not see them before commit. Store-owned transactions roll
back on exception; joined commit/rollback remains application-controlled. Application rollback removes both domain
and tuple writes, and no later snapshot observes them. Both snapshot and transaction return the block value and
propagate exceptions.

Unique violations, deadlocks, serialization failures, lock timeouts, and busy errors propagate unchanged. There are
no internal retries. Deterministic specs use Queue/latches for serialized memory/non-WAL-SQLite writers and
committed server/WAL writers, and include the viewer+banned revoke interleaving that must never allow a mixed
snapshot.

#### 5.5 Adapter and query-plan verification

Local SQL specs run on SQLite without a server, including dirty-pragma rejection. Owner/CI runs real PostgreSQL,
MySQL, and MariaDB cells for InnoDB prerequisites, collation, raw-SQL distinction pairs, actual-transaction
isolation probes, accepted/rejected isolation, row locks, MVCC writers, and query plans; these are not simulated as
SQLite successes. Labels identify adapter, transaction owner, isolation, and writer model.

Using representative data and adapter-appropriate analysis, EXPLAIN assertions accept equivalent covering plans
but reject avoidable full scans for selective paths:

- exact direct uses `<table>_key`;
- subject chunks/objects_with use `<table>_by_subject` and preserve binary id order;
- cursor read uses primary-key order and id predicate;
- object/subject delete selections use their key indexes;
- expiry uses `(expires_at,id)` without an avoidable separate id sort.

Queue/latch ordering is mandatory where locks can be forced. Adapter-specific lock ordering or injected-error unit
specs replace timing-dependent shared tests where necessary.

#### 5.6 SQL README and install

Document the exact public API, both requires and CLI groups, idempotent install followed by migration, provider
configuration, app-database transaction rationale, stable joined isolation and BEGIN/COMMIT cost, immediate SQLite
writes and busy handler, indexes/collations, UTC whole-second expiry, cleanup scheduling, one table per schema,
qualified tables, and large-table operational migrations. Install itself never runs migration or connects.

#### 5.7 Deterministic benchmark protocol

`bench/data.rb` and `bench/run.rb` produce comparative measurements, never a performance gate. `make bench/authz`
is independent of `test/all`, uses `DATABASE_URL` or a temporary SQLite file removed afterwards, and never starts a
server or container. Empty `DATABASE_URL` is unset.

**Generation and validation.** Validate every numeric environment override as a positive Integer before opening or
migrating a database; name the offending variable on failure. Defaults are:

| Setting | Environment variable | Default |
|---|---|---|
| users | `AUTHZ_BENCH_USERS` | 10,000 |
| groups | `AUTHZ_BENCH_GROUPS` | 500 |
| group depth | `AUTHZ_BENCH_GROUP_DEPTH` | 3 |
| memberships per group | `AUTHZ_BENCH_GROUP_MEMBERS` | 50 |
| folders | `AUTHZ_BENCH_FOLDERS` | 2,000 |
| folder depth | `AUTHZ_BENCH_FOLDER_DEPTH` | 6 |
| documents | `AUTHZ_BENCH_DOCUMENTS` | 100,000 |
| seed | `AUTHZ_BENCH_SEED` | 12,345 |
| warmups | `AUTHZ_BENCH_WARMUP` | 3 |
| measured iterations | `AUTHZ_BENCH_ITERATIONS` | 20 |

Use a local `Random` seeded by `AUTHZ_BENCH_SEED`, deterministic id formats and stable iteration order. Never call
global `srand` or depend on hash randomization, wall-clock time, database row ids, or process id. Generated ids sort
in generation order. Groups reach configured nesting depth, folders form configured-depth parent trees, and every
document has exactly one owner and parent plus up to three editor/viewer grants including group grants. Select 10%
public through explicit `Ref.wildcard("user")` Tuple values and 1% banned. For a nonzero tiny data set, select at
least one of each so those paths remain exercised. All percentage, grant, and scenario choices come from the local
seed and settings.

Write generated data through `Writer#write_each`. Return a scenario catalog containing the exact objects and
expected outcomes. Repeating generation with identical settings produces identical sorted `[Tuple#key,expires_at]`
Arrays, write order, wildcard values, and catalog; changing only seed preserves sizes/id formats while changing at
least one grant or catalog entry. The documented tiny end-to-end run uses users 20, groups 6, group depth 3, group
members 3, folders 12, folder depth 2, documents 40, warmup 1, and measured iterations 2. Tiny mode may reduce
check_many and write-batch fixture sizes proportionally, prints those sizes, and retains both single and batch
cases and at least one public and banned document.

**Correctness preflight.** Before any warmup or measured sample, assert the catalog through the real public API. A
failure exits nonzero, names the scenario, and prints no timing table. At minimum prove:

- direct owner, nested-group, and configured-depth folder inheritance allow; no-path and banned deny with expected
  reasons;
- check_many returns exactly 50 unique Ref keys (or the printed tiny size) in input order, and every Decision equals
  a separate single check;
- typical-user and all-public-user lookups equal independently computed allowed page ids in byte order, with exact
  count, `complete`, and `next_after`; every returned id passes a fresh Checker call outside the lookup's memo and
  snapshot, and a present cursor's follow-up page has no duplicates or gaps;
- expand has the expected root object/permission and catalogued inheritance path;
- one-tuple and 500-tuple writes return inserted counts 1 and 500 with zero deleted, immediate reruns return the
  same counts, and independent reads find exactly one stored Tuple per unique key.

**Measurement and statistics.** Setup, migration, generation, preflight, and warmups are excluded. Run the configured
warmups followed by measured iterations. Immediately around each complete public call use
`Process.clock_gettime(Process::CLOCK_MONOTONIC, :float_second)` and report milliseconds, including argument
validation, snapshots, events, and all store work.

Median is the middle sorted value for odd sample count and the arithmetic mean of the two middle values for even
count. p95 uses nearest rank: sort ascending and select one-based element `ceil(0.95 * n)`, without interpolation.
Query-count median uses the same median rule. Print warmup/measured counts and every scenario's raw sample count.

Install a Sequel query logger only around measured regions and keep it enabled for every measured scenario so its
overhead is consistent. Count every SELECT, INSERT, UPDATE, DELETE, BEGIN, COMMIT, and ROLLBACK; never infer counts
from method calls or omit transaction statements. One-tuple and 500-tuple write scenarios measure the entire Writer
call and repeatedly upsert deterministic fixtures, so data does not grow and inserted values remain input counts.
Any inter-scenario cleanup is labelled setup and excluded.

**Report.** Include all eleven rows: direct owner, nested group, configured-depth folder, denied, banned,
check_many, typical-user lookup, all-public-user lookup, expand, one-tuple write, and 500-tuple write. Each row has
scenario, sample count, median ms, nearest-rank p95 ms, and median query count. Print seed, every size and iteration
setting, Ruby description, both authz versions, Sequel and adapter versions, database adapter/server version, and
connection-relevant settings. SQLite reports library version and `journal_mode`, `synchronous`, `busy_timeout`, and
`foreign_keys`; server adapters report server version and isolation/fractional-second-relevant session settings.
Never print credentials or the full URL. Setup time and tuple counts may be separately labelled excluded. Numbers
are comparative with no absolute thresholds: correct runs exit 0 regardless of regressions, while invalid data,
correctness failures, and operational errors fail.

### 6. Life cycle and operational documentation

#### 6.1 Adoption, backfill and shadow

The Life cycle guide gives executable-shaped samples in this order: install/migrate; schema/refs; same-transaction
dual writes with rollback on Failure; application backfill operation using write_each outside request transactions;
application-owned domain coverage reconciliation; doctor; read-only verify; app-owned shadow; then enforcement. Shadow computes existing and authz answers, returns the existing answer while disabled, and reports
disagreement through application diagnostics. Checker always returns its real answer.

Doctor is not domain-coverage proof. It detects an empty table, empty relations, and unknown tuples; the app must
compare expected domain records with actual backfill results even when the table is nonempty.

Idempotent upsert reruns are not concurrency safety. Safe backfill/reconciliation requires:

1. Enable same-transaction dual writes before reading historical data.
2. Read pages from a consistent domain snapshot and record source versions/updated-at values.
3. Lock source rows or use an app-owned namespace write lock when applying differences; run large backfills outside
   request transactions.
4. Prevent superseded backfill generations from continuing.
5. Before enforcement or destructive reconciliation, briefly exclude domain writers or take the same lock, fresh-
   read expected and actual state, apply the final difference, and run a final drift check.
6. Keep enforcement disabled until every worker finishes and that check passes.

Without locks/pause, use version-checked application writes and repeat until no drift remains. Never rely on upsert
ordering: an old page can resurrect a revoked grant, and a stale reconciliation delete can remove a new grant.

#### 6.2 Three-deploy relation rename

Cover both tuple `relation` and subject-set `subject_relation` uses:

1. Deploy old+new schema with permissions reading both, and writers atomically dual-writing both. Old instances
   may continue old-only writes during the rolling deploy.
2. Backfill new-name Tuples through Writer. Retire every old-only writer, deploy new-only writers while readers
   still accept both, run shadow comparisons and the locked final drift check.
3. Only after checks pass, remove the old schema name so old rows become inert. Run read-only verify; use --fix
   only when no writer can recreate old rows; final-verify and remove compatibility code.

When forms collapse to one canonical Tuple key, deduplicate before write_each by sorting canonical tuples by key
and emitting exactly one per key. Merge expiries toward the later instant; nil/permanent is later than every Time.
Input enumeration order never chooses expiry. Use public values and Writer, not direct-table rewrites.

#### 6.3 Bounded, privacy-safe application-policy caching

This is a recipe using mankai-cache, not Engine behavior. A Decision key logically contains separate components
for schema release, persistent tuple version, HMAC-derived subject token, HMAC-derived object token, and permission.
Canonical subject/object identity is digested with a keyed HMAC; raw personal ids and the secret never appear in
keys or logs. Every README and guide provider snippet reads the HMAC secret and settings from `target["settings"]`
(`Hanami::Settings` with a `dry-types` minimum-size constraint, never `ENV[...]` inside provider snippets, per
`DocsAndRepoChecks#check_readme_env_in_providers`). Cache notifications may expose full keys, so subscribers must
avoid sensitive decision-key logging.

Schema release changes on every deploy affecting schema, refs, limits, or policy semantics even with no tuple
write. Tuple version is an Integer in the same shared persistent cache, incremented with
`cache.increment(version_key, 1, expires_in: nil)` after every committed tuple write/delete/backfill/
reconciliation transaction and after cleanup. Rolled-back transactions do not increment. Every process uses that
shared store, never per-process memory.

Decision fetch always uses `cache.fetch(decision_key, expires_in: SHORT_TTL)`, including permanent tuples. When
relevant tuples expire, effective TTL is no greater than the earliest relevant expiry. Executable recipe specs
cover every key component, schema-release invalidation, post-commit version increments visible to two cache
instances, and a fake-clock missed-invalidation stale window.

The guide demonstrates that commit-to-increment races, process crash/increment failure, manual SQL, and writers
that do not increment can leave stale allow or deny entries until TTL. Immediate-revocation policies must bypass
the cache or explicitly tolerate this window.

#### 6.4 Multi-tenancy and operations

Document tenants only as schema data: globally unique ids, organization member/admin guards in every permission,
roles as data, expiring support access, offboarding, and optional app-built per-tenant Engines guarded by a Mutex.
A guard such as `all(:editor, from(:org, :member))` prevents a stray editor tuple alone from granting. Repositories
still scope by tenant, slices are boot-time code boundaries rather than request-selected tenants, and public user
wildcards are not tenant grants.

Operations cover monitoring denial/limit/incomplete rates and write failures, expand debugging, JSONL export,
cleanup scheduling, doctor/verify after schema changes, whole-transaction retry boundaries, and deliberate removal.

### 7. Demo app (`examples/demo_app`)

Add both path dependencies in `[:default, :cli]` and refresh the demo lockfile. Add:

- `lib/demo_app/authz_schema.rb` with user, group member, greeting owner/viewer, group grants, explicit public user
  wildcard, edit=owner and view=any(edit,viewer);
- `config/providers/authz.rb` using `Hanami.env?(:test)` (never `ENV[...]` inside providers, per
  `Mankai/NoEnvInProviders`) for memory-in-test / SQL-otherwise so checker and greeting policy resolve without a
  database connection or thread in test;
- explicit greeting struct at `app/structs/greeting.rb` inheriting from `DemoApp::DB::Struct` (never `Struct.new`)
  mapped in refs, greeting policy, minimal show action/route/escaped view (and `# auto_register: false` on any
  base class under `app/*.rb`, per `demo_app_checks.rb`);
- authz table migration, nullable archived greeting migration, and regenerated reviewed `config/db/structure.sql`;
- `app/operations/authz/backfill_greetings.rb` inheriting from `DemoApp::Operation` (`< Dry::Operation`, composing
  with `step`, per principle 6) constructing real Tuples with `Ref.wildcard("user")` and passing them to
  `write_each`, never production wildcard fixture text;
- real `hanami authz ...` subprocess CLI smoke specs running through `examples/demo_app` (which bundles `hanami`
  and `hanami-cli`).

Both view and edit deny `:archived`. Show validates `id` as a positive Integer and requires one String `user` query
id of 1–255 codepoints satisfying reference rules. Reject wildcard, whitespace, controls, `#`, `@`, `:`, malformed
encoding, and non-String values before Ref construction or repository/Checker calls. Action validation returns 422;
an earlier Rack rejection may return 400. A comment marks the query identity as demo-only. Missing, denied, and
archived greetings use the same reason-free 404 body through `require_allowed!(..., deny_as: :not_found)`. Views
escape content.

Request/backfill specs cover owner/viewer allow, unrelated denial, missing/denied equivalence, archived request and
direct edit policy, invalid id/user cases including wildcard and malformed UTF-8, public access before/after
backfill, and idempotent rerun with one public Tuple per greeting. Each example starts with empty authz memory
via `examples/demo_app/spec/support/authz.rb`: supply a fresh store before boot or, in an `after`/`ensure` hook,
page `authz.store.read(..., expired: true)` and delete every Tuple through Writer. Do not assume a clear method;
cleanup includes wildcard and expired rows.

Owner or CI prepares `DEMO_DATABASE_URL` with `HANAMI_ENV=test bundle exec hanami db prepare` from the demo,
regenerates and inspects structure.sql for archived, authz columns and all three indexes, then runs `make
test/demo`. CI runs migrations and full demo specs against PostgreSQL. Local work without the provisioned database
leaves these as explicit owner/CI gates and starts no server.

### 8. Repository, CI and documentation wiring

Repository changes:

- Root `Gemfile`: both path gems only (no `hanami` or `hanami-cli` in the root bundle; no per-gem Gemfiles).
  Refresh root and demo lockfiles.
- `Makefile`: add both to `GEMS` and any descriptive gem lists.
- `tasks/Makefile.lint`: add both package directories to `LINT_PACKAGES`.
- `.reek.yml`: add `gems/mankai-authz/spec` and `gems/mankai-authz-sql/spec` to `exclude_paths` (matching all
  existing gems; keep `gems/mankai-authz-sql/lib` and `bench/` clean under Reek).
- `tools/principles/checks/docs_and_repo_checks.rb`: add `"mankai-authz"` to `CORE_PLUGGABLE_GEMS`, both gem
  directories to `RUBOCOP_PACKAGES`, and `"mankai-authz" => ["lib/mankai/authz/instrumenter.rb", "mankai.authz"]`
  to `EVENT_FILES`.
- `tools/principles/rubocop/cops/mankai/no_unsafe_eval.rb` (and `tools/principles/spec/cops/mankai/no_unsafe_eval_spec.rb`):
  already updated in this change to permit block-only `instance_eval(&block)` (used by `Schema.define`) while
  continuing to reject string `eval`/`instance_eval(String)`.
- `tasks/Makefile.test`: add `test/authz`, `test/authz-sql` to `.PHONY` and `test/all`; add `test/authz-sql` to
  `test/sql-all` while preserving all existing four SQL gems (`mankai-jobs-sql`, `mankai-cache-sql`,
  `mankai-sockets-sql`, `mankai-workflows-sql`) and `test/hardening-sql`; update matrix descriptions to five SQL
  gems; add independent `bench/authz`, not a `test/all` dependency.
- `scripts/test-matrix`: include `mankai-authz-sql` in every SQLite/server loop alongside the existing four SQL
  gems and `hardening-sql` and retain aggregate failure logs.
- `.github/workflows/db-matrix.yml`: add core and SQL authz paths to PR filters and run `test/sql-all` for SQLite
  and each provisioned server cell. Preserve label/nightly/dispatch behavior.
- `.github/workflows/test.yml` and `lint.yml`: keep existing broad `gems`/demo/tooling path gates and stable
  required result jobs; ensure build artifacts and demo bundle include both gems. Do not require path-filtered
  workflow jobs or per-Ruby matrix jobs in branch protection.
- `.github/workflows/docs.yml`: retain workflow-level docs paths, including `docs/**`, `gems/*/README.md`,
  navigation and contributor inputs; verify new inputs are covered rather than adding duplicate stale paths.
- Demo job applies all migrations and runs request/backfill suites. Structure regeneration/review remains an
  explicit owner or suitably provisioned CI step.

Documentation changes:

- Root `README.md`, `docs/index.md`, and Zensical site description list authorization and both gems.
- `docs/get-started/installation.md` covers groups, install, migration, and provider setup.
- `docs/reference/authz/index.md` and `docs/reference/authz-sql/index.md` include the source gem READMEs through
  `pymdownx.snippets`; included links are absolute or resolve from the including page.
- `docs/guides/authz/` covers checks/policies, SQL operation, adoption/life cycle, caching, and testing, linked
  from `docs/guides/index.md`.
- `docs/explanation/authz.md` covers tuples, evaluation, wildcards, unique ids, snapshots, limit denial, and lookup
  completeness, linked from concepts material.
- `zensical.toml` adds guides, explanation, and both reference pages to navigation.
- `docs/reference/compatibility.md` records the resulting eleven gems and five SQL gems for this change (nine and
  four at the baseline, plus two and one), Hanami 3 provider/CLI support, and `mankai-authz-sql` in the tested
  database matrix without changing established version-support rules. Do not infer any other repository totals.
- `AGENTS.md`, `CONTRIBUTING.md`, and `docs/contributing/development.md` document the resulting eleven-gem layout,
  root bundle/worktree conventions, `test/authz`, `test/authz-sql`, five-gem `test/sql-all` (plus
  `test/hardening-sql`) and matrix, `bench/authz`, demo migration/structure requirements, and docs inputs.

Run strict `make docs/build` after all edits.

### 9. Specs and test ownership

Every delta behavior needs a focused spec; the following homes prevent coverage from being only happy-path
integration tests.

| Area | Required proof |
|---|---|
| references and schema | Exact constructor/parser matrix, UTF-8/US-ASCII and malformed encodings, codepoint boundaries, Unicode whitespace/control, deep input/result immutability, wildcard positions, callable refs, tuple precedence, deterministic Tarjan/SCC edge selection and BFS cycle paths |
| evaluator | Ordered direct/wildcard/set/from reads, full truth tables, depth-before-cycle/memo/store, max-depth own reads, positive-proof cuts, depth-aware yes/no memo, truncated reads, shared check_many budget and post-exhaustion behavior, programming errors before storage |
| expander | Every node kind, full static skeleton after depth/budget failures, exact read cap versus list caps and flags, disallowed-row accounting, ordered data, exact to_h key order and to_text suffixes |
| lookuper | Fresh per-candidate memo/full budget including standalone :limit agreement, normalized wildcard triples and chunk counts, per-chunk distinct/order/global merge limit, identity candidates, deterministic semi-naive SCC and confirmation rounds, safe-prefix cuts, after eligibility/memo key (including outer `from` read), sentinel/frontier handling, every stop/cursor/completeness case including unchanged original cursor and terminal incomplete |
| Writer | Raw-count/parse/schema/expiry/conflict precedence, duplicate-last validation, sorted atomic writes, stable upserts, lazy backfill and joined partial-commit semantics, whole delete_all transaction and exhaustion probe, guarded cleanup, one clock/event and no internal retry |
| Store contracts | RSpec `store_examples.rb` and Minitest `store_contract.rb`: all argument failures before empty returns, concrete empty values, exact subject/read filters, expiry, binary order, normalized chunks, canonical cursors including huge values, stable upsert position, delete batches, snapshot/transaction block values, Queue/latch concurrency |
| Memory | Reentrant Monitor over every public operation, no half writes, explicit no-rollback behavior |
| SQL | Shared RSpec + Minitest contracts plus raw distinction pairs, all collations/sizes, UTC String/Time drivers without global changes, floored UTC `now` predicates, immediate writes, repeated delete predicates/guards, stable same-connection isolation checks and one-connection pool, storage corruption table/id (including `DISTINCT` `MIN(id)` path), `Hanami::Diagnostics::MissingTables` unit spec, adapter-labelled locks/MVCC/EXPLAIN |
| provider/action/observability | Every setting boundary and invalid factory/store, `prepare` event registration, five keys with no boot storage work, independent & shared-store slices, `HANAMI_SLICES` partial boot, explicit no-op stop, Engine validation/readers, action argument/halt behavior, exact success/failure/exception event key sets and id-free values |
| CLI/testing/loading | Direct discovery in both require orders and core-only unknown install, exact options/stdout/stderr/SystemExit matrix, one-snapshot raw reads and multi-page exports/verify, corruption abort barriers, real executable smoke in demo/isolated install, child-process testing load boundaries, `loading_spec.rb` (`gem_loader.eager_load(force: true)`), Sandbox/matchers/assertions/shared examples/Minitest contract |
| documentation recipes | Executable cache key/release/version/TTL and missed-invalidation examples, deterministic rename merge, backfill drift examples, demo request/backfill isolation |

Local gates cover memory and SQLite. Owner/CI runs every real server adapter/isolation/collation/lock/MVCC/query-plan
cell and the migrated PostgreSQL demo; no local skipped test is relabelled as server proof.

### 10. Code smells to avoid

- Keep schema building, graph validation, evaluation, expansion, discovery, storage conversion, and CLI adapters in
  small components that satisfy the pinned RuboCop configuration, all 27 `Mankai/*` cops, `rubocop-performance`,
  `rubocop-rspec`, and Reek (`make lint/all` including `lint/quality` and `lint/reek`) with **zero**
  `# rubocop:disable` comments (neither `Lint/RescueException` in `instrumenter.rb` nor `Security/Eval` in
  `Migration.apply` is needed under the designs in 4.11 and 5.2). Place 1:1 class/module specs in `spec/unit/` and
  multi-concern or cross-class specs (`errors_spec.rb`, SQL transaction/snapshot/expiry/errors/storage_format/
  query_plan specs, and `bench/{data,run}_spec.rb`) under `spec/integration/` so `RSpec/DescribeClass` and
  `RSpec/SpecFilePathFormat` in `tools/quality/rubocop/rules.yml` pass without allowlist edits. Every offense
  requires refactoring, not a disable.
- Pass Ref/SubjectSet/Tuple/Limits/Evaluation values rather than primitive argument clusters. Keep text and domain
  objects at Coerce and SQL rows at the storage decoder.
- Centralize expiry predicates per store, SQL row conversion, budget arithmetic, normalized subject triples, and
  subject-filter predicates. Do not reimplement lookup authorization through a second evaluator.
- Do not retain request state on shared components. Only short-lived per-call state is mutable; shared Memory state
  is Monitor-guarded.
- Avoid speculative base classes, cache hooks, fast-path switches, tenant parameters, and unused settings. The
  provider's required explicit no-op stop is lifecycle documentation, not dead extension machinery.
- Comments explain security and database reasoning rather than restating code.

### 11. Order of work

Run focused specs and lint after each step; do not layer new work on failures.

1. Scaffold both gems with current contributor/changie conventions, root and demo dependency wiring,
   `tools/principles/` registry entries, `.reek.yml` spec exclusions, build/test/lint targets, and direct
   conditional loading.
2. Implement immutable `Data.define` values, Coerce/refs, Limits, errors, and schema builder/validator/deterministic
   graph.
3. Implement RSpec `store_examples.rb`, Minitest `store_contract.rb`, and synchronized Memory store.
4. Implement check budget/evaluation and expander; then lookup normalized discovery, SCC fixpoint, independent final
   checks, and cursor state machine.
5. Implement Instrumenter, Checker, Writer, Engine, Action, provider (`prepare`/`start`/`stop`), and opt-in testing
   helpers.
6. Implement direct core CLI commands and their snapshot/error/exit behavior.
7. Implement SQL Migration (no-`eval`), `Hanami::Diagnostics`, UTC rows, Store reads/writes/locks/snapshot
   isolation, direct install, and adapter-aware specs.
8. Implement deterministic benchmark and bench target.
9. Complete READMEs, life cycle recipes, docs/navigation/compatibility/contributor wiring, demo and request/backfill
   specs, and real CLI smoke tests.
10. Run package/CLI/local gates, record explicit owner/CI server and demo gates, and address all findings.

### 12. Verification commands and release gates

Run local commands from the repository/worktree root:

```bash
openspec validate --all --strict
make lint/all                                     # RuboCop, Mankai/* cops, principles-check, lint/tools, lint/quality (rubocop-performance/rspec + Reek), ShellCheck
make test/principles
make test/quality
scripts/changelog-check origin/<actual-pr-base>   # full history available
make test/all                                     # three consecutive passing runs (includes test/hardening and test/quality)
make build PKG_DIR=<scratch-directory>
make bench/authz                                  # once on SQLite; retain comparative report
make docs/build                                   # strict
```

Verify that new code, comments, and docs follow repository naming and attribution standards (no competing-framework
names or AI attribution markers), without rewriting pre-existing documentation.

After `make build`, inspect both gem packages for licenses, READMEs, generated CHANGELOGs, provider/CLI/diagnostics
entry points, testing helpers (`testing.rb`, `store_examples.rb`, `store_contract.rb`), and SQL template, and
confirm `bench/` and `spec/` are absent. Install both into an isolated gem location and, without source-tree
paths, require and Zeitwerk eager-load core and SQL. Run real Hanami CLI smoke against those built/installed gems
(using `examples/demo_app`'s Hanami bundle or an isolated Hanami CLI bundle): core-only and combined discovery,
allowed/denied checks, malformed numeric status, and install twice.

Local verification uses SQLite only and must not invoke `db/up` or provision a server. Owner or CI additionally
runs the full five-SQL-gem matrix (plus `test/hardening-sql`) on SQLite and every configured
PostgreSQL/MySQL/MariaDB version, all real adapter isolation/collation/locking/MVCC/query-plan cells, and the
migrated demo/structure review. These are recorded release gates, not silent skips.

### 13. Report back

Report files added/changed by area; per-suite test counts and the three full-suite results; lint, principles-check,
quality/Reek, OpenSpec, changelog and strict docs results; package contents/install/eager-load and real CLI smoke
results; the complete comparative benchmark table and metadata; and each owner/CI matrix/demo gate with its result
or explicit pending owner. List any deviation from a delta with rationale. Do not invent totals for unaudited
repository state.

### 14. Definition of done

- [ ] Every rule in the 13 deltas has an implementation and a focused test home, with no duplicate competing
      algorithm.
- [ ] References and schemas are deeply immutable `Data.define` values, encoding is exact, and wildcard acceptance
      matches the matrix.
- [ ] Check, expand, and lookup implement their single normative algorithms, including depth/cycle/memo/budget
      ordering, static expansion skeletons, independent lookup checks, and explicit stop/cursor/completeness rules.
- [ ] Every nonempty public read uses one clock and stable snapshot; the documented empty `check_many` fast path
      uses neither, and weak/unknown joined SQL isolation raises before an authorization read on the same
      connection.
- [ ] Writes are validated and atomic at their documented boundaries; bulk deletion is one outer transaction,
      cleanup is guarded, upserts preserve identity, and no database error is internally retried.
- [ ] Physical corruption raises `StorageFormatError` with table/id and is never auto-deleted; well-formed schema
      drift follows verify/Writer behavior.
- [ ] Provider implements `prepare`, `start`, and `stop` cleanly; boot is cheap, validated, and retry-safe; stop
      releases no app/shared resource; direct CLI discovery works in either require order; and every CLI branch has
      exact output and explicit status.
- [ ] `mankai-authz-sql` wires `Hanami::Diagnostics::MissingTables` with unit specs and Zeitwerk ignore.
- [ ] Event key sets and counts are exact and contain no object/subject ids or sensitive exception content; READMEs
      match `EVENTS` 1:1.
- [ ] Testing helpers (`testing.rb`, RSpec `store_examples.rb`, Minitest `store_contract.rb`) are packaged and
      opt-in; `loading_spec.rb` eager-loads both gems; shared Store and concurrency examples are deterministic
      without sleeps.
- [ ] READMEs, adoption/drift/rename/cache guidance, docs/navigation/compatibility/contributor files, demo and
      benchmark are complete.
- [ ] Local `make lint/all` (including `lint/quality`/`lint/reek`/`lint/tools`), `make test/principles`,
      `make test/quality`, OpenSpec validation, changelog check, three full test runs, package install/eager-load,
      real CLI smoke, SQLite benchmark, and strict docs gates pass. Owner/CI full five-SQL-gem matrix (plus
      `test/hardening-sql`) and migrated PostgreSQL demo are passed or explicitly recorded as pending release gates.
- [ ] Both changie configurations (`2006-01-02` date format) and fragments, `tools/principles/` registry entries,
      `.reek.yml` spec exclusions, and both lockfiles are updated; generated changelogs are not hand-edited and
      `openspec/config.yaml` is unchanged.
