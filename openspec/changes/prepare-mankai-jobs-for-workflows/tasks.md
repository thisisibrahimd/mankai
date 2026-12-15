# Tasks

## 1. Job ids

- [ ] 1.1 Add `mankai-id` to the `mankai-jobs` gemspec and the root `Gemfile`, and verify `bundle install` and `make test/jobs` pass
- [ ] 1.2 Add the `id_generator` provider setting (default: `IdType.new(prefix: "job")`), pass it to `EnvelopeBuilder`, enforce the 36-character limit, and verify specs for the default format, ordering, a custom generator and an over-long id
- [ ] 1.3 Add jobs-sql specs that store and look up prefixed ids and old UUID ids (admin `job`, retry, discard), and verify on the database matrix with `make test/matrix`
- [ ] 1.4 Update the jobs guides and reference to show the new id format and `id_generator`, and verify `make docs/build`

## 2. Library jobs

- [ ] 2.1 Implement the `library_jobs` setting and `Registry::Library` (the reserved `mankai.` namespace, lazy resolution, the Performable check), and verify a spec for each scenario in `specs/jobs/library-jobs`
- [ ] 2.2 Make `EnvelopeBuilder` skip the slice key prefix for `mankai.` keys, and verify with a slice-scoped provider spec
- [ ] 2.3 Document `library_jobs` in the jobs reference for gem authors, and verify `make docs/build`
- [ ] 2.4 Verify the MODIFIED requirements in `specs/jobs/job-definition` and
  `specs/jobs/provider` (strict resolution with a mapped library key, and the provider defaults),
  including each of their scenarios

## 3. Transaction database

- [ ] 3.1 Add `Backend#transaction_database` (`@api private`) and verify specs for rollback, joint
  commit, the `silence_polling` case and the wake-up listener case on SQLite and `make test/matrix`

## 4. Release preparation

- [ ] 4.1 Add changelog fragments for `mankai-jobs` and `mankai-jobs-sql`, bump the SQL gem's dependency constraint, refresh both lockfiles, and verify `make all` and `make test/demo`
