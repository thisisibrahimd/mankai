# Proposal

## Why

Hanami apps hand-write authorization checks that scatter across actions, views and repos, cannot share
access through groups or folders without new code each time, and list objects with queries that drift from
the checks. Relationship-based authorization (Zanzibar-style) solves this, but existing servers add a
service to run and a second database to keep in sync.

## What Changes

- Add `gems/mankai-authz`: a Ruby schema language for namespaces, relations and permissions (`any`, `all`,
  `but_not`, `from`); relation tuples as value objects; an engine with `check`, `check_many`, `expand` and
  paged `lookup_objects`; a validating Writer; an in-memory store; a public `Engine`; a dry-system provider;
  an action helper; Hanami CLI commands; opt-in test helpers (Sandbox, RSpec matchers, Minitest assertions,
  RSpec shared store examples, and a Minitest store contract); dry-monitor events.
- Add `gems/mankai-authz-sql`: a Sequel store keeping tuples in one table of the app's own database
  (SQLite, PostgreSQL, MySQL, MariaDB), its migration, `Hanami::Diagnostics` missing-table integration,
  `hanami authz install`, and a benchmark script.
- Domain objects can be passed directly through an explicit `refs` map in the provider.
- Safety by default: an allow requires a genuine positive path; depth limits, budgets, truncated reads,
  store errors and tuples the current schema no longer allows never manufacture one. Data-cycle cuts are
  branch-local, recursive negation is rejected at schema validation, and every lookup candidate passes an
  independent final check. Each nonempty public read uses one stable snapshot and one evaluation time; the empty
  `check_many` fast path uses neither. Wildcards
  require explicit construction and event payloads carry no ids.
- READMEs cover the life cycle (adoption with backfill, shadow rollout, schema changes, sync, operations,
  removal), a multi-tenant recipe and a caching recipe with mankai-cache.
- The demo app gains a small sharing example; the repo tooling lists both gems.
- **Out of scope (phase 1):** tenants inside the gem, a built-in authorization-proof cache,
  `lookup_subjects`, SQL fast paths, read replicas, consistency tokens, an HTTP API, compatibility with other
  authorization services, conditions in the schema, a view helper, route guards, a policy base class, and
  background threads. Later-phase features and speculative hooks are not added.

## Capabilities

### New Capabilities
- `authz/schema`: declaring namespaces, relations, allowed subjects and permissions in Ruby, validated at boot.
- `authz/references`: object, subject-set and tuple references, id rules, wildcards and the domain-object `refs` map.
- `authz/check`: deciding whether a subject has a permission on an object, safely and consistently.
- `authz/expand`: explaining who has a permission on an object and through which relationships.
- `authz/lookup`: listing the objects of a namespace a subject has a permission on, with paging.
- `authz/writes`: writing, deleting and expiring relation tuples with validation and transactions.
- `authz/stores`: the store contract, its snapshot and transaction semantics, and the memory store.
- `authz/sql-store`: keeping tuples in a SQL table, its migration, diagnostics, and install command.
- `authz/hanami-integration`: the Engine, provider, action helper and CLI commands.
- `authz/observability`: events on the notifications bus.
- `authz/testing`: the Sandbox, matchers, assertions, RSpec shared store examples, and Minitest store contract.
- `authz/benchmark`: a repeatable measurement of query counts and timings.
- `authz/documentation`: the READMEs, including the life cycle, multi-tenant and caching recipes.

## Impact

- New: `gems/mankai-authz`, `gems/mankai-authz-sql`, and `openspec/changes/add-mankai-authz/`.
- Changed: root `Gemfile` and `Gemfile.lock`, `Makefile` (`GEMS`), `tasks/Makefile.lint`
  (`LINT_PACKAGES`), `tasks/Makefile.test` (`test/authz`, `test/authz-sql`, `test/sql-all` preserving
  `test/hardening-sql`, `bench/authz`), `.reek.yml` (`exclude_paths` for both new `spec/` directories),
  `tools/principles/checks/docs_and_repo_checks.rb`, `tools/principles/rubocop/cops/mankai/no_unsafe_eval.rb`
  (and its unit spec, permitting zero-arg `Schema.define` block `instance_eval`), `scripts/test-matrix`,
  `.github/workflows/db-matrix.yml`, root `README.md`, `AGENTS.md`, the docs site and `zensical.toml`, and
  `examples/demo_app` (bundle lockfile, schema, provider, policy, route, action, view, migrations, backfill
  operation, and real Hanami CLI smoke).
- Dependencies: `mankai-authz` depends on `dry-system`, `dry-monads`, and `zeitwerk`; `mankai-authz-sql`
  depends on `mankai-authz` (`~> 0.1.0`), `sequel`, and `zeitwerk`. Neither `hanami` nor `hanami-cli` is added
  to the root `Gemfile`, preserving standalone Hanami-free unit test execution for every gem (principle 12);
  real `hanami authz` CLI smoke tests run through `examples/demo_app` (which bundles Hanami 3). No new services.
- Apps adopting it add one table to their database and must use ids that are unique within each namespace
  across all tenants. Authorization reads that join an app transaction require stable-snapshot isolation.
- Local verification uses SQLite only. PostgreSQL, MySQL, MariaDB and the demo app require the owner or CI;
  they remain explicit release gates rather than silently skipped checks.
