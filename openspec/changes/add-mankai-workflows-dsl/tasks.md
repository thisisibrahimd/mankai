# Tasks

## 1. Scaffolding

- [ ] 1.1 Create `gems/mankai-workflows-dsl` (gemspec, version 0.1.0, changie, pinned rubocop, Zeitwerk loader), add `test/workflows-dsl` and CI, and verify `make lint/all` and an empty suite pass
- [ ] 1.2 Vendor the JSON Schema and CTK features for the pinned DSL tag under `spec/fixtures/dsl/`, and verify a script checks them against the tag's digest

## 2. Documents and expressions

- [ ] 2.1 Evaluate the `jq` and `ruby-jq` bindings against the result rules, host-defined `now` and disabled builtins; implement `Expressions` on the chosen one; verify specs for `specs/workflows-dsl/expressions`
- [ ] 2.2 Implement the loader (explicit `definitions`, schema validation with pointers, compilation, digest, subflow resolution, the static `$secrets` check), and verify specs for `specs/workflows-dsl/documents` and the secrets boot errors
- [ ] 2.3 Implement the interpreter workflow (registration per document, snapshot in history, state, automatic continue-as-new), and verify a 100,000-item `for` spec

## 3. Language

- [ ] 3.1 Implement `do`, `set`, `switch`, `for`, `if`, flow directives, `raise` and `wait`, and verify specs for those scenarios in `specs/workflows-dsl/flow`
- [ ] 3.2 Implement `try`, `catch`, `retry`, `fork` and timeouts on the core scopes, futures and `retrying`, and verify the remaining flow specs
- [ ] 3.3 Implement the data flow (transformations, schemas, runtime arguments, deterministic timestamps), and verify specs for `specs/workflows-dsl/data-flow`
- [ ] 3.4 Implement the error mapping (types, statuses, instance pointers, both URI bases), and verify specs for `specs/workflows-dsl/errors`

## 4. Calls and processes

- [ ] 4.1 Implement HTTP calls, custom function mapping, secrets resolution and the five authentication schemes, and verify their specs, with a local HTTP test server
- [ ] 4.2 Implement OpenAPI, A2A and MCP calls, and verify specs against fixture servers
- [ ] 4.3 Implement gRPC and AsyncAPI (Kafka, AMQP, MQTT bindings as optional gems), and verify specs against containers started by `make db/up`-style targets
- [ ] 4.4 Implement `run: workflow` and the opt-in `container`, `script` and `shell` processes, and verify specs for `specs/workflows-dsl/processes`

## 5. Events and lifecycle

- [ ] 5.1 Implement the jq matcher, `listen` (strategies, `read`, `foreach`), `emit` and `schedule`, and verify specs for `specs/workflows-dsl/events`
- [ ] 5.2 Implement lifecycle CloudEvents (both namespaces, bus and intake targets), and verify specs for `specs/workflows-dsl/lifecycle-events`

## 6. Conformance and docs

- [ ] 6.1 Run the CTK with cucumber against the memory and SQL stores, with explicit skips mapped to the coverage table, and verify specs for `specs/workflows-dsl/conformance`
- [ ] 6.2 Add a replay corpus of recorded document histories, and verify that CI replays it on every change to the interpreter
- [ ] 6.3 Write the guide "Workflows as documents", the coverage page (versions, features, deviations) and the libjq install notes, then verify `make docs/build`
- [ ] 6.4 Add a document-based workflow to the demo app, add a changelog fragment, update AGENTS.md (ten gems), and verify `make all` and `make test/demo`

## Workflow follow-up

- Register the `mankai-workflows-dsl` trusted publisher shortly before the first release.
