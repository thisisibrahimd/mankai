# Proposal

## Why

mankai-workflows runs entirely on mankai-jobs, but three things stand in its way today:
- It can't register its own internal jobs, because the registry only resolves keys under the
  app's `jobs.` namespace.
- It can't reach the database connection on which transactional jobs commit.
- Job ids are random UUIDs, while the rest of the stack moves to time-ordered, prefixed ids.

## What Changes

- **Job ids become prefixed lowercase ULIDs** (`job_01jf8x6r3k9q2m5v7w4y0z1a2b`), generated with
  `mankai-id`.
  - Existing UUID ids stay valid everywhere: lookups, retries and admin.
  - A new `id_generator` setting lets an app choose another generator.
  - Ids written to storage change format, so this is called out in the changelog. It isn't
    **BREAKING**, because ids were always opaque strings.
- **Library jobs.** A new `library_jobs` setting maps reserved `mankai.*` job keys to container
  keys, so gems can ship their own jobs without opening the registry to arbitrary keys.
- **The transaction database.** The SQL backend exposes the `Sequel::Database` its transactional
  jobs commit on, so a library can write in the same transaction as a job's completion.
- `mankai-jobs` gains a runtime dependency on `mankai-id`.

## Capabilities

### New Capabilities

- `jobs/library-jobs`: registering jobs shipped by other gems under reserved keys.
- `jobs-sql/transaction-database`: exposing the connection on which transactional jobs commit.

### Modified Capabilities

- `jobs/job-ids`: the default id becomes `job_` plus a lowercase ULID, with a configurable generator; UUID ids stay valid.
- `jobs/job-definition`: strict resolution also accepts keys mapped in `library_jobs`.
- `jobs/provider`: adds the `id_generator` and `library_jobs` settings.

## Impact

- `mankai-jobs`:
  - `EnvelopeBuilder` (default `id_generator`)
  - `ProviderSource` (the `id_generator` and `library_jobs` settings)
  - `Registry` (a library-jobs layer in front of the app registry)
  - the gemspec gains `mankai-id`
- `mankai-jobs-sql`: `Backend#transaction_database`, and specs that check prefixed ids fit the
  existing `uuid` column (`String size: 36`). No migration is needed.
- Releases: `mankai-id` 0.1.0 first, then minor releases of `mankai-jobs` and `mankai-jobs-sql`.
  The SQL gem's `~> x.y.0` constraint is bumped, and both lockfiles are refreshed.
