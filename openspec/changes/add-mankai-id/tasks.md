# Tasks

## 1. Gem scaffolding

- [x] 1.1 Create `gems/mankai-id` (gemspec with dry-monads and zeitwerk, `version.rb` at 0.1.0, LICENSE crediting Mankai contributors, `.rspec`, `.changie.yaml`, `.changes/`, pinned `.rubocop.yml` from `make lint/config`) and verify `gem build` succeeds
- [x] 1.2 Add the gem to the root `Gemfile`, add `test/id` and lint targets in `tasks/Makefile.*`, add it to `test/all`, and verify `make test/id` runs an empty suite
- [x] 1.3 Add the gem to `test.yml`, `lint.yml` and the gem build job in `.github/workflows/`, and verify with `make lint/all`

## 2. ULIDs

- [x] 2.1 Implement lowercase Crockford encoding and decoding plus byte conversion, and verify round-trip specs, including the largest value `7zzzzzzzzzzzzzzzzzzzzzzzzz`
- [x] 2.2 Implement `ULID.generate` with monotonic mode and overflow error, and verify specs for a fixed clock across 4 threads (unique and ordered) and for overflow
- [x] 2.3 Implement deterministic `generate(time:, random:)` and verify that two seeded `Random`s give equal ULIDs
- [x] 2.4 Implement `parse`, `normalize` and `time` with the failure reasons in `specs/id/ulid`, and verify one spec per scenario
- [x] 2.5 Reset the monotonic state in a forked child (process id check), and verify a spec that forks within the parent's last millisecond and gets a different ULID

## 3. Prefixed ids

- [x] 3.1 Implement `IdType` validation (prefix and delimiter rules) and verify specs for every valid and invalid example in `specs/id/prefixed-ids`
- [x] 3.2 Implement `IdType#generate`, `#parse`, `#valid?`, `#time` and `#length`, plus the `Id` value, and verify specs for delimiters `_ - : . / -- :: x` and the empty delimiter
- [x] 3.3 Implement `Mankai::ID.parse(str, delimiter:)` for unknown prefixes and verify its specs
- [x] 3.4 Share the prefix and delimiter rules between `IdType.new` and `Mankai::ID.parse` (`:invalid_prefix`, `ConfigurationError` for a bad delimiter), and verify specs for uppercase, digits, spaces, 64 letters and the empty delimiter

## 4. Docs and release

- [x] 4.1 Write the gem README (included by `docs/reference/id/index.md`), add it to `zensical.toml` nav and the compatibility table, and verify `make docs/build` passes in strict mode
- [x] 4.2 Add a changelog fragment with `make changie/new GEM_NAME=mankai-id`, update AGENTS.md (seven gems, `test/id`), and verify `make all` passes

## Workflow follow-up

- Register the `mankai-id` trusted publisher on rubygems.org shortly before the first release.
- Release `mankai-id` 0.1.0 before `prepare-mankai-jobs-for-workflows` ships.
