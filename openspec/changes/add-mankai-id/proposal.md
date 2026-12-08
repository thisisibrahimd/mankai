# Proposal

## Why

mankai-jobs creates its ids with `SecureRandom.uuid`. mankai-workflows needs ids that sort by
creation time, read well in logs and URLs, and show what they identify (`run_…`, `job_…`).
Several gems need this, so it belongs in one small gem rather than being copied into each.

## What Changes

- New gem `mankai-id` that generates and parses **lowercase ULIDs**: 26 characters of Crockford
  base32, time-ordered, 128 bits.
- **Prefixed ids**: an id type is a lowercase-letter prefix plus any delimiter the app chooses,
  such as `run_01jf…`, `run-01jf…`, `run:01jf…` or `run01jf…`.
- **Deterministic generation** from a given time and source of randomness, so mankai-workflows
  can create the same id again during replay.
- **Parsing and validation**, returning Results, and reading an id's creation time.
- No Hanami dependency. It depends only on dry-monads and Zeitwerk, like the other gems.

## Capabilities

### New Capabilities

- `id/ulid`: generating, encoding, parsing and ordering lowercase ULIDs.
- `id/prefixed-ids`: id types made of a lowercase prefix, a delimiter and a ULID.

### Modified Capabilities

None.

## Impact

- New gem at `gems/mankai-id`, with its own version, changie state, pinned `.rubocop.yml`, a
  `test/id` make target, and a CI and release entry.
- Users: mankai-jobs (change `prepare-mankai-jobs-for-workflows`) and mankai-workflows.
- Docs: a reference page under `docs/reference/id/` and a row in the compatibility table.
- One-time release setup: a seventh trusted publisher on rubygems.org.
