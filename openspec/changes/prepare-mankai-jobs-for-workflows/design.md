# Design

## Context

- **Job ids:** `EnvelopeBuilder` takes an `id_generator:` (default `SecureRandom.uuid`), but the
  provider doesn't expose it. jobs-sql stores the id in `records.uuid`, a `String` of size 36 with
  a unique index.
- **The registry** (`registry.rb`) resolves only keys under `jobs_namespace`, deliberately: it's
  the only place where a stored string becomes code.
- **Transactional jobs** finish through `finish_within_transaction` on the backend's `store`
  (`store.rb`; `backend.rb` passes it as `transaction_store: store` in `build_worker`), which uses
  the gateway database. The optional quiet copy is used only for polling. Since jobs 0.2.0, worker
  processes also hold a wake-up connection (`Wakeup::Mechanism`; PostgreSQL `NOTIFY`, SQLite
  `data_version`, or the in-process hub), and the stores signal it after the transaction commits.
  `transaction_database` SHALL be the app's gateway database, not the polling copy or the
  wake-up listener connection.

## Goals / Non-Goals

**Goals:**

- Additive changes only, with no migration.
- Keep the registry's strictness: no constant lookup, and no keys outside an explicit list.

**Non-Goals:**

- Renaming the `uuid` column. Doing that needs a migration, which isn't worth it for a column
  name.
- A general plugin system for library jobs. A map of keys is enough.

## Decisions

- **The `job` prefix with `_`.** A job id is 30 characters, which fits the 36-character column.
  The default generator wraps `Mankai::ID::IdType.new(prefix: "job")` in a callable
  (`-> { JOB_ID.generate }`), since `IdType` defines `#generate` rather than `#call`.
  *Alternative:* unprefixed ULIDs, which would make job ids indistinguishable from other ids in
  logs.
- **Validation boundaries (principles 5 & 9).** `ProviderSource#start` validates `id_generator`
  (`respond_to?(:call)`), `library_jobs` (Hash of non-empty String keys/values), and
  `jobs_namespace` **before** registering components or memoizing ivars (keeping `start` retry-safe
  and side-effect free—never invoking `id_generator.call` at boot). At enqueue time,
  `EnvelopeBuilder` validates that the generated id is a non-empty `String` of at most 36 bytes and
  returns `Failure[:invalid_options, message]` through `Enqueuer#call`'s total `Result` contract.
- **Library jobs map to container keys, not objects.** Objects would have to exist when the jobs
  provider boots, but the workflows provider that builds them boots later and depends on the
  jobs provider. `Registry::Library` stores a frozen copy (`map.dup.freeze`) of string container
  keys and resolves `container[container_key]` fresh on **every** enqueue and perform (never
  caching component instances, preserving `Hanami.app.reload` per principle 10).
- **How lookup works:** `Registry::Library` wraps the app or slice registry. A key starting with
  `mankai.` is looked up only in the library map (resolving from the slice container if present,
  otherwise falling back to `slice.app` when the library provider lives on the app); any other key
  is looked up only in the app registry. `jobs_namespace` cannot equal `"mankai"` or start with
  `"mankai."`, which is checked at boot.
- **`EnvelopeBuilder` skips the slice key prefix for `mankai.` keys,** so a slice-scoped provider
  stores library keys unchanged (explicit cross-boundary namespace per principle 7).
- **Sibling inspection readers (`@api private`, `@since 0.3.0`).** `Backend` exposes
  `transaction_database` (returning `store.db`), `in_transaction_mode`, and `on_hung_mode` for
  sibling gems (`mankai-workflows-sql`) so they never couple to internal `Backend#options`.

## Risks / Trade-offs

- [Mixed id formats in one table] → Ids are opaque strings everywhere. Specs cover lookups and
  retries of UUID-era jobs.
- [Apps that parsed job ids as UUIDs] → The changelog entry calls out the new format, and
  `id_generator: -> { SecureRandom.uuid }` restores the old behaviour.
- [Global `mankai.*` namespace across slices] → Intentional principle 7 exception matching explicit
  cross-slice qualified keys; each library job still runs against its owning provider's container.
- [Private sibling contract for `transaction_database` / `in_transaction_mode` / `on_hung_mode`] →
  Pinned across sibling gems via `~> 0.3.0` constraints.

## Migration Plan

1. `mankai-id` 0.1.0 is already in the repo and root `Gemfile`.
2. Release `mankai-jobs` and `mankai-jobs-sql` as `0.3.0` (bumping `mankai-jobs-sql.gemspec` to
   `~> 0.3.0` and removing the now-unused `require "securerandom"` in `envelope_builder.rb`).
3. To roll back, set `id_generator` back to the old UUID generator. The other changes are additive.
