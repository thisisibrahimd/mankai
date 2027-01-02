# Tasks

## 1. Job ids

- [x] 1.1 Add `mankai-id` (`~> 0.1`) to `mankai-jobs.gemspec` (it is already in the root `Gemfile`), remove the now-unused `require "securerandom"` in `envelope_builder.rb`, and verify `bundle install` and `make test/jobs` pass
- [x] 1.2 Add the `id_generator` provider setting (default: `JOB_ID = Mankai::ID::IdType.new(prefix: "job"); -> { JOB_ID.generate }`), validate `respond_to?(:call)` at boot before registering components, pass it to `EnvelopeBuilder`, validate non-empty `String` of at most 36 bytes returning `Failure[:invalid_options, message]`, and verify specs for default format, ordering, custom generator, non-callable boot error, invalid/over-long id, and post-fork monotonic ids
- [x] 1.3 Add jobs-sql specs that store and look up prefixed ids and old UUID ids (admin `job`, retry, discard), and verify on the database matrix with `make test/matrix`
- [x] 1.4 Update `gems/mankai-jobs/README.md` (1:1 defaults parity) and the jobs guides/reference to show the new id format and `id_generator`, and verify `make docs/build`

## 2. Library jobs

- [x] 2.1 Implement the `library_jobs` setting (copied and frozen via `dup.freeze`), boot-time validation of `library_jobs` and `jobs_namespace` (`"mankai"` / `"mankai."`) before component registration, and `Registry::Library` (fresh per-call resolution, Performable check, slice-to-app fallback), and verify a spec for each scenario in `specs/jobs/library-jobs`
- [x] 2.2 Make `EnvelopeBuilder` skip the slice key prefix for `mankai.` keys, and verify with a slice-scoped provider spec (including `HANAMI_SLICES` partial loading)
- [x] 2.3 Document `library_jobs` in `gems/mankai-jobs/README.md` and the jobs reference for gem authors, and verify `make docs/build`
- [x] 2.4 Verify the MODIFIED requirements in `specs/jobs/job-definition` and
  `specs/jobs/provider` (strict resolution with a mapped library key, and the provider defaults),
  including each of their scenarios

## 3. Transaction database & sibling readers

- [x] 3.1 Add `Backend#transaction_database`, `in_transaction_mode`, and `on_hung_mode` (`@api private`, `@since 0.3.0`) and verify specs for rollback, joint commit, `silence_polling`, wake-up listener, and mode readers on SQLite and `make test/matrix`

## 4. Release preparation

- [x] 4.1 Verify `@api` and `@since 0.3.0` YARD tags on all new APIs, add changelog fragments for `mankai-jobs` and `mankai-jobs-sql`, bump `mankai-jobs-sql.gemspec` pin to `~> 0.3.0` (deferred to the `0.3.0` release commit per user choice), refresh lockfiles, and verify `make lint/all`, `make test/all`, and `make test/demo`
