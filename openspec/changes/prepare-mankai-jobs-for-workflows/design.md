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
  *Alternative:* unprefixed ULIDs, which would make job ids indistinguishable from other ids in
  logs.
- **Library jobs map to container keys, not objects.** Objects would have to exist when the jobs
  provider boots, but the workflows provider that builds them boots later and depends on the
  jobs provider. Container keys resolve lazily, which breaks the cycle and stays explicit
  (principle 1).
- **How lookup works:** `Registry::Library` wraps the app or slice registry. A key starting with
  `mankai.` is looked up only in the library map; any other key is looked up only in the app
  registry. `jobs_namespace` can't start with `mankai`, which is checked at boot.
- **`EnvelopeBuilder` skips the slice key prefix for `mankai.` keys,** so a slice-scoped provider
  stores library keys unchanged.
- **`transaction_database` is `@api private`,** for sibling gems. It returns `store.db`.

## Risks / Trade-offs

- [Mixed id formats in one table] → Ids are opaque strings everywhere. Specs cover lookups and
  retries of UUID-era jobs.
- [Apps that parsed job ids as UUIDs] → The changelog entry calls out the new format, and
  `id_generator: -> { SecureRandom.uuid }` restores the old behaviour.

## Migration Plan

1. Release `mankai-id` 0.1.0.
2. Release `mankai-jobs` and `mankai-jobs-sql` as minor versions. Bump the SQL gem's constraint,
   then run `bundle install` in the repo root and the demo app.
3. To roll back, set `id_generator` back to the old UUID generator. The other changes are additive.
