# Tasks

## 1. Scaffolding

- [ ] 1.1 Create `gems/mankai-workflows-dsl` (gemspec with `authors = ["Mankai contributors"]`, `required_ruby_version = ">= 3.3"`, `rubygems_mfa_required = "true"`, explicit `files` including `schemas/**/*` and excluding `spec/`, `hanami_diagnostics` metadata, zero `hanami`/server runtime deps, all direct requires declared; `version.rb` 0.1.0; `.changie.yaml` with `2006-01-02` date; pinned `.rubocop.yml`; Zeitwerk loader with ignores; `spec/integration/loading_spec.rb`), register in `tools/principles/checks/docs_and_repo_checks.rb`, add `test/workflows-dsl` and CI, and verify `make lint/all` passes
- [ ] 1.2 Vendor the runtime JSON Schema under packaged `gems/mankai-workflows-dsl/schemas/` and CTK Cucumber features under `spec/fixtures/dsl/` (excluded from `.gem`), and verify a script checks both against the pinned DSL tag's digest

## 2. Documents and expressions

- [ ] 2.1 Evaluate `jq` and `ruby-jq` bindings against result rules, host-defined `now`, and disabled builtins; implement thread-local/pooled, fork-safe, CPU/output-bounded `Expressions` (no shared `jq_state`, freed on `stop`); verify concurrent & fork specs for `specs/workflows-dsl/expressions`
- [ ] 2.2 Implement `Mankai::Workflows::DSL::Error < Mankai::Workflows::Error` hierarchy, `Loader` (explicit `definitions`, `YAML.safe_load` with limits, schema validation with disabled remote `$ref`, compilation, digest, subflow resolution, static `$secrets` & inline-credential rejection in both strict/loose modes, zero DB queries at boot), `hanami workflows dsl check` CLI, and `Hanami::Diagnostics` + unit specs
- [ ] 2.3 Implement the interpreter workflow (registration per document with slice support, snapshot in history, state, bounded automatic continue-as-new), and verify a 100,000-item `for` spec

## 3. Language

- [ ] 3.1 Implement `do`, `set`, `switch`, `for`, `if`, bounded flow directives, `raise` and `wait`, and verify specs for those scenarios in `specs/workflows-dsl/flow`
- [ ] 3.2 Implement `try`, `catch`, `retry`, `fork` and timeouts on the core scopes, futures and `retrying`, and verify the remaining flow specs
- [ ] 3.3 Implement the data flow (transformations, schemas, runtime arguments, deterministic timestamps), and verify specs for `specs/workflows-dsl/data-flow`
- [ ] 3.4 Implement the error mapping (types, statuses, instance pointers, both URI bases), and verify specs for `specs/workflows-dsl/errors`

## 4. Calls and processes

- [ ] 4.1 Implement HTTP calls (SSRF defaults, redirect cap + cross-origin auth header stripping, TLS verify, response body byte cap, bounded `Zlib::Inflate`, timeouts), custom function mapping (fresh container resolution), plain-Ruby secrets resolver (wired to `Hanami::Settings` in provider, scrubbed from errors/logs), and the five auth schemes with injected thread-safe monotonic OAuth2/OIDC token cache (lock never held across HTTP), and verify specs with a local HTTP test server
- [ ] 4.2 Implement OpenAPI, A2A and MCP calls, and verify specs against fixture servers
- [ ] 4.3 Implement gRPC and AsyncAPI (Kafka, AMQP, MQTT bindings loaded lazily via exact `LoadError#path` guards raising actionable `ConfigurationError`), and verify specs against containers started by `make db/up`-style targets
- [ ] 4.4 Implement `run: workflow` and hardened opt-in `container`, `script` (local root confinement / remote digest pinning), and `shell` (argv-only default, `unsetenv_others: true`, `pgroup: true` cleanup, output caps) processes, and verify specs for `specs/workflows-dsl/processes`

## 5. Events, provider lifecycle & lifecycle CloudEvents

- [ ] 5.1 Implement the bounded jq matcher, `listen` (strategies, `read`, `foreach`), `emit` and `schedule`, and verify specs for `specs/workflows-dsl/events`
- [ ] 5.2 Implement `ProviderSource` (`prepare` upfront event registration without caching a null instrumenter, retry-safe zero-DB `start`, idempotent `stop` releasing caches/libjq/listeners) and lifecycle CloudEvents published via pre-registered `mankai.workflows_dsl.lifecycle_event` (opt-in intake delivery defaulting to `false` with loop cap), and verify specs for `specs/workflows-dsl/lifecycle-events`

## 6. Conformance, testing helpers & docs

- [ ] 6.1 Run the CTK with cucumber against the memory and SQL stores, with explicit skips via Cucumber tags mapped to the coverage table (never RSpec `xit`), ship both RSpec and Minitest test helpers, and verify specs for `specs/workflows-dsl/conformance`
- [ ] 6.2 Add a replay corpus of recorded document histories and `tools/hardening/` coverage (YAML/jq adversarial fuzzing, SSRF/redirect/token-cache lock-free IO, fork-safe `Expressions`, provider late-notifications/retry contract), and verify CI replays it on every change to the interpreter
- [ ] 6.3 Write the README (1:1 defaults/events parity, standalone Ruby usage, custom handler/resolver contracts), the guide "Workflows as documents", the coverage page (versions, features, deviations) and the libjq install notes, then verify `make docs/build`
- [ ] 6.4 Verify YARD `@api`/`@since 0.1.0`, add a document-based workflow to the demo app, add a changelog fragment, update AGENTS.md (ten gems), and verify `make lint/all`, `make test/hardening`, `make test/all`, and `make test/demo`

## Workflow follow-up

- Register the `mankai-workflows-dsl` trusted publisher shortly before the first release.
