# Tasks

## 1. Storage

- [ ] 1.1 Write the additive migration template and `install --upgrade`, and verify it applies on top of the phase 1 schema across `make test/matrix`

## 2. Concurrency and scopes

- [ ] 2.1 Implement the multi-Fiber scheduler, `async`, `wait_all` and `wait_any`, and verify specs for `specs/workflows/concurrency`, plus property-based replay of random interleavings
- [ ] 2.2 Implement cancellation scopes, `with_timeout` and `retrying`, and verify specs for `specs/workflows/cancellation-scopes`
- [ ] 2.3 Document concurrency and scopes in a new guide page and verify `make docs/build`

## 3. Children and updates

- [ ] 3.1 Implement child workflows (start, await, parent-close policies, lock ordering), and verify specs for `specs/workflows/child-workflows`, including a race between the parent's cancel and the child's completion on the matrix
- [ ] 3.2 Implement updates (validator, acceptance, reply, client polling, idempotent ids), and verify specs for `specs/workflows/updates`
- [ ] 3.3 Document children and updates and verify `make docs/build`

## 4. Long-running activities

- [ ] 4.1 Implement heartbeats, the heartbeat timeout in the watchdog, and cancellation through heartbeats, and verify specs for those scenarios in `specs/workflows/heartbeats`
- [ ] 4.2 Implement async completion with digest-only tokens, and verify specs for success and token reuse
- [ ] 4.3 Implement local activities, and verify specs for `specs/workflows/local-activities`

## 5. Evolving and long-lived workflows

- [ ] 5.1 Implement `patched?` and `deprecate_patch`, and verify specs for `specs/workflows/versioning` with replay fixtures from before and after the patch
- [ ] 5.2 Implement continue-as-new, signal carry-over and the suggestion flag, and verify specs for `specs/workflows/continue-as-new`
- [ ] 5.3 Implement the `Saga` helper, and verify specs for `specs/workflows/sagas`
- [ ] 5.4 Implement suspend and resume (held activities, CLI commands, notifications), and verify specs for `specs/workflows/suspension`
- [ ] 5.5 Document versioning, continue-as-new, sagas and suspension, and verify `make docs/build`

## 6. Extensibility and search

- [ ] 6.1 Implement the `notify` hook, the payload codec and the three interceptor chains, and verify specs for `specs/workflows/extensibility`
- [ ] 6.2 Implement memo and declared search attributes with `list(where:)`, and verify specs for `specs/workflows/search` on the matrix
- [ ] 6.3 Document the codec, interceptors and search, add changelog fragments for both gems, and verify `make all`

## 7. Integration

- [ ] 7.1 Extend the demo app with a workflow that fans out to two activities, waits for an update, and starts a child; verify it end to end on PostgreSQL with a worker restart in the middle
