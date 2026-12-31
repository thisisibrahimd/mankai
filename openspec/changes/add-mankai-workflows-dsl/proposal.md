# Proposal

## Why

Some teams want workflows as portable, vendor-neutral documents that other runtimes and tools
understand, not only as Ruby. The CNCF Serverless Workflow DSL (the Open Workflow Specification)
is that standard. By the end of phase 3, mankai-workflows has every engine capability the DSL
needs, so a separate gem can run DSL documents with no YAML-specific code in the core.

## What Changes

- **New gem `mankai-workflows-dsl`:** a DSL 1.x runtime built on mankai-workflows.
- **Documents:**
  - YAML or JSON documents listed explicitly in config, validated against the spec's JSON Schema
    at boot, and compiled once
  - registered as one workflow type per document
  - a snapshot of the document stored in each run's history
- **The interpreter is an ordinary `Mankai::Workflows::Workflow`.** It runs all 12 task types:
  `call`, `do`, `emit`, `for`, `fork`, `listen`, `raise`, `run`, `set`, `switch`, `try` and `wait`.
- **Language support:**
  - flow directives
  - the data flow (`input`, `output`, `export`, schemas, `$context` and the runtime arguments)
  - timeouts, retries, and the spec's error types
  - jq expressions in strict and loose modes
- **Calls:** HTTP, OpenAPI, gRPC, AsyncAPI, A2A and MCP. Custom functions map explicitly to app
  activities.
- **Authentication:** basic, bearer, digest, OAuth2 and OIDC.
- **Secrets:** resolved via an explicit plain-Ruby secrets map/resolver (wired to `Hanami::Settings`
  by the Hanami provider), resolved only inside call/process activities, with plaintext inline YAML
  credentials rejected at boot.
- **Processes:** `run: workflow` (subflows); `run: container`, `script` and `shell` only when
  allowed per document, isolated with `unsetenv_others: true`, explicit argv arrays, output caps,
  and process-group cleanup.
- **Events and schedules:** `listen`, `emit` and `schedule` on the phase 3 event engine.
- **Lifecycle CloudEvents** under both `io.serverlessworkflow.*` and
  `org.open-workflow-specification.*`, published through pre-registered
  `mankai.workflows_dsl.lifecycle_event` notifications (intake delivery opt-in, default `false`).
- **The conformance test kit** (Gherkin features) runs in CI.
- **Documented deviations:** `$secrets` is limited to call/process request expressions (excluding
  `output.as`/`export.as`); inline literal credentials are rejected; remote catalogs are opt-in;
  HTTP calls enforce SSRF, redirect, TLS, and body-size defaults.

## Capabilities

### New Capabilities

- `workflows-dsl/documents`: loading, validating, registering, snapshotting and versioning
  documents.
- `workflows-dsl/expressions`: jq evaluation, its result rules, determinism and modes.
- `workflows-dsl/flow`: `do`, `set`, `switch`, `for`, `if`, flow directives, `raise`, `try`,
  `catch`, `retry`, `wait`, `fork` and timeouts.
- `workflows-dsl/data-flow`: input, output and export transformations, schemas, and runtime
  arguments.
- `workflows-dsl/errors`: the spec's error types, URIs and statuses.
- `workflows-dsl/calls`: protocol calls, custom functions, authentication and secrets.
- `workflows-dsl/processes`: `run: workflow`, `container`, `script` and `shell`.
- `workflows-dsl/events`: `listen`, `emit` and `schedule`.
- `workflows-dsl/lifecycle-events`: the spec's workflow and task lifecycle CloudEvents.
- `workflows-dsl/conformance`: running the conformance kit, and declaring coverage.

### Modified Capabilities

None.

## Impact

- New gem `gems/mankai-workflows-dsl`, with `test/workflows-dsl`, CI and release setup.
- New dependencies:
  - a jq binding (native libjq)
  - a JSON Schema validator
  - HTTP and protocol clients, loaded only when a document uses them
- Docs: a guide section "Workflows as documents" and a coverage page.
- Depends on `add-workflow-events-and-schedules`.
