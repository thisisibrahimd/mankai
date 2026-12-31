# Design

## Context

- **Phases 1–3** (`add-mankai-workflows`, `add-workflow-composition`,
  `add-workflow-events-and-schedules`) give the core every capability the DSL needs.
- **The DSL's normative requirements** (from `dsl.md` and `dsl-reference.md` in the specification
  repository) are:
  - all 12 default task types
  - jq as the expression language, with its result and error rules
  - runtime arguments made available
  - abrupt timeouts that raise the `timeout` error
  - a secrets mechanism, raising `authorization` when a secret is missing
  - both event namespaces throughout 1.x
- Passing the conformance kit is recommended (SHOULD).

## Goals / Non-Goals

**Goals:**

- No code in mankai-workflows that knows about documents. Every capability the DSL uses is a
  public core feature that Ruby workflows can use too.
- Deterministic replay of documents, including after the files change or the gem upgrades.

**Non-Goals:**

- Expression languages other than jq (optional in the spec).
- Fetching remote documents or catalogs by default. That's opt-in, with an allow-list and pinned
  digests.
- A visual editor or diagrams.

## Decisions

### How the two gems fit together

```
config.definitions ──► Loader (YAML/JSON → JSON Schema validate → compile to task tree)
                          │ registers one core workflow type per document
                          ▼
Mankai::Workflows::DSL::Interpreter < Mankai::Workflows::Workflow
   run(document_digest:, input:)
     walks the compiled tree; each task becomes core calls:
       call/run(process)  → activity(...)            set/switch/for/if → Ruby control flow
       wait               → sleep                     fork → async + wait_all / wait_any
       try/catch/retry    → rescue + retrying          listen → wait_for_events (jq matcher)
       emit               → emit                       run: workflow → child / start_child
       task timeout       → with_timeout               task.* events → notify
```

**The core ↔ DSL contract, with the phase that delivers each core capability:**

| DSL need | Core capability | Phase |
|---|---|---|
| Durable progress, statuses, errors | history, replay, CNCF statuses, `Problem` | 1 |
| `wait`, workflow `timeout` | `sleep`, `execution_timeout` | 1 |
| calls, processes | activities, retry policy, timeouts, queues | 1 |
| `$workflow.*`, `$task.startedAt`, jq `now` | `info`, deterministic `now` | 1 |
| `fork`, `compete` | `async`, `wait_all`, `wait_any(cancel_rest:)` | 2 |
| task `timeout` | `with_timeout` | 2 |
| `try` with `retry` | `retrying` | 2 |
| `run: workflow` | child workflows, parent-close policies | 2 |
| suspend and resume | suspension | 2 |
| long documents | continue-as-new | 2 |
| `task.*` events | `notify` (`mankai.workflows.custom`) | 2 |
| interpreter upgrades | `patched?` | 2 |
| `listen`, correlation, `emit`, `schedule` | events, subscriptions, pluggable matchers, schedules | 3 |

### Document identity, snapshots & packaging

- The type name is the `definitions` key (slice-qualified when registered in a Hanami slice).
- YAML documents are parsed via `YAML.safe_load` with explicit size, depth, and alias limits, and
  JSON Schema validation disables remote `$ref` fetching. The runtime JSON Schema lives in a
  packaged directory (`schemas/`, NEVER under `spec/` so `.gem` builds pass `GemspecChecks`).
- `document.namespace`, `name` and `version` are used only to resolve subflows.
- `WorkflowStarted` stores the compiled document (JSON) and its SHA-256 digest. The interpreter
  rebuilds the tree from the snapshot, never from the file, so editing a file changes only new runs.
- Continue-as-new carries the snapshot forward, capped by `max_continuations` and `max_task_steps`
  so backward `then` jumps cannot create unbounded infinite loops.
- All gem exceptions inherit from `Mankai::Workflows::DSL::Error < Mankai::Workflows::Error`
  (`ConfigurationError`, `DocumentError`, `ExpressionError`, etc.), preserving `cause`.

### The interpreter's state

The state is a position (a JSON Pointer into the tree, plus `for` and `fork` frames), `$context`,
the current task's input, and the workflow metadata. All of it is JSON, which is what makes
automatic continue-as-new possible: when `info.continue_as_new_suggested` is true, at the next
task boundary the interpreter calls `continue_as_new(state:)`.

### Interpreter upgrades are versioned

A gem release that changes the commands the interpreter issues for a given document is guarded
with `patched?`. CI replays a corpus of recorded document histories from earlier releases.

### jq (thread-safe & bounded)

- **Binding:** behind one injected `Expressions` component (no class/global mutable state). The
  candidates are the `jq` gem (libjq, 2026, security-focused) and `ruby-jq` (libjq, older but
  widely used). The choice is made in task 2.1 by the spec's result rules and support for
  host-defined functions; the other stays a fallback.
- **`now`:** the deterministic `now` is supplied as a host-defined function, without altering the
  author's expression text.
- **Disabled builtins:** `env`, `$ENV`, `input`, `inputs` and `input_filename` are undefined.
- **Thread-safe caching & fork safety (principles 3 & 9):** Native `libjq`'s `jq_state` is NOT
  thread-safe; compiled programs are held in thread-local or mutex-checked-out per-thread pools
  inside the `Expressions` component (never shared across threads concurrently) and reset after
  `fork` (`@pid != Process.pid`).
- **Execution bounds (principle 17):** Expression evaluation enforces configurable CPU/step/time
  and output-size limits, especially when the `jq` matcher runs inside the event intake DB
  transaction.

### Secrets & authentication

- **The spec's availability table** allows `$secrets` in task definitions, `input.from`,
  `output.as` and `export.as`. Any of those, except call and process request arguments, would write
  the secret into history.
- **Mankai is stricter:** `$secrets` may appear only in request-side expressions evaluated inside a
  call or process activity (`with`, `endpoint`, `headers`, authentication, process environment and
  arguments)—explicitly forbidden in `output.as` and `export.as` (checked in both strict and loose
  modes). Plaintext literal credentials inside inline YAML auth policies are rejected at boot
  (requiring `$secrets` references) so credentials are never snapshotted into `workflow_events`.
- **Enforcement:** the loader checks this statically, by finding `$secrets` in each expression's
  parsed form, and rejects forbidden uses at boot. Known secret values and `Authorization` headers
  are scrubbed from recorded error details and structured logs.
- **Source (principles 2, 8 & 12):** Core classes accept a plain Ruby secrets map or resolver
  callable (`#call(name)`) via constructor kwargs (zero `Hanami` constant in core). `ProviderSource`
  wires an explicit map of secret names to `target["settings"]` keys when running in Hanami.
- **Token cache (principles 3 & 9):** In-process OAuth2/OIDC token caching lives in an injected
  component (never class state), guarded by a `Mutex` that is **never held across the token
  endpoint HTTP call**, bounded in entry count, expired via `Process::CLOCK_MONOTONIC`, cleared on
  `stop`, and reset after `fork`.

### Custom functions, protocols & HTTP security

- **Built-in protocol calls** are activities shipped by the gem, under `activities.mankai_dsl.*`,
  registered by its provider (slice-scoped when registered inside a slice).
- **App functions** map explicitly: `functions: {"chargeCard" => "activities.charge_card"}` (stored
  as string container keys resolved fresh per run for `Hanami.app.reload`).
- **Outbound HTTP / protocol security defaults (principle 17):**
  - SSRF protection on by default: block loopback, RFC1918 private ranges, link-local, and cloud
    metadata IPs (`127.0.0.0/8`, `10.0.0.0/8`, `169.254.169.254`, `::1`, `fc00::/7`), allow only
    `https://` by default (configurable allowlist/opt-in for local dev/HTTP), verify TLS
    certificates, and enforce connect/read timeouts.
  - Redirects capped (default max 5 hops) and MUST strip `Authorization` and `Cookie` headers on
    cross-origin redirects.
  - Response bodies enforce a configurable max byte limit and bounded `Zlib::Inflate` before
    decoding or persisting into history.
- **Order of protocols & optional requires (principles 12 & 18):**
  1. HTTP and OpenAPI first, since they're the most used.
  2. Then A2A and MCP, which are JSON-RPC over HTTP.
  3. Then gRPC (`grpc` gem, dynamic descriptors) and AsyncAPI (Kafka, AMQP, MQTT), each behind a
     lazy optional gem loaded with an exact `LoadError#path` guard raising an actionable
     `ConfigurationError` naming the exact gem to add to `Gemfile`.

### Processes (hardened defaults)

- Disabled unless allowed per document type and per kind: `processes: {"etl" => [:script]}`.
- `Process.spawn` defaults to `unsetenv_others: true` (passing only explicit `environment` entries,
  never leaking worker `ENV` secrets like `DATABASE_URL`), runs in its own process group
  (`pgroup: true`) so timeout/cancellation sends `SIGTERM`/`SIGKILL` (or `docker rm -f`), and caps
  captured `stdout`/`stderr` bytes.
- Shell commands require explicit argv arrays (`command` + `arguments`) by default—never falling
  back to shell-string execution unless explicitly opted in per document.
- `run: script` restricts local `source` paths to an explicit root directory (no `..` traversal)
  and requires an explicit allowlist + pinned SHA-256 digest for remote `source` URLs.
- `run: container` (`docker`/`podman`) forbids `--privileged`, host volume mounts, and
  `--network=host` by default, requiring an image allowlist and configurable CPU/memory caps.

### Lifecycle events & provider lifecycle

- **Provider lifecycle (principles 9 & 13):** `ProviderSource` implements `prepare` (registering
  `mankai.workflows_dsl.lifecycle_event` and any DSL bus events up front), `start` (validating
  documents/config in pure Ruby with **zero DB queries**, zero threads), and `stop` (clearing token
  caches, releasing `libjq` resources, unsubscribing listeners). Editing YAML definitions triggers
  a P10 restart-only warning in development reload loops.
- **Lifecycle events:** Built from core notifications plus `mankai.workflows.custom` from the
  interpreter, wrapped as CNCF CloudEvents (both `org.open-workflow-specification.*` and
  `io.serverlessworkflow.*` `type` attributes) and published onto the pre-registered
  `mankai.workflows_dsl.lifecycle_event` bus event. Optional delivery into the core event intake
  defaults to `false` (explicit opt-in) with a loop-prevention depth cap so `listen.to: {any: []}`
  cannot trigger infinite workflow storms.
- **Diagnostics (principle 20):** Declares `spec.metadata["hanami_diagnostics"]` (Zeitwerk-ignored)
  for missing `libjq`, invalid document JSON Schema pointers, missing optional protocol gems,
  forbidden `$secrets` locations, and unallowed `run:` process kinds.

### Conformance

- The CTK features are vendored from the specification repository at the pinned DSL tag under
  `spec/fixtures/dsl/` (excluded from packaged `.gem` files).
- They run with `cucumber` as a development dependency.
- Each feature's tag is mapped to the coverage table, so unimplemented features are skipped via
  Cucumber tag filtering (never RSpec `xit`), never silently.

## Risks / Trade-offs

- [Native C `libjq` dependency vs JRuby portability (principles 3 & 12 tension)] → Install docs
  for macOS, Debian, and Alpine; boot check + `Hanami::Diagnostics` report a missing library
  clearly; `Expressions` stays behind a clean interface so an FFI/JRuby backend can plug in later.
- [CNCF runtime 403 on missing `$secrets` vs fail-fast boot validation (principle 5 tension)] →
  Static secret names referenced in documents are checked against `config.secrets` at boot by
  default (strict P5), with an explicit opt-in `allow_missing_secrets_at_boot: true` mode for CTK
  conformance testing where missing secrets raise `authorization` (403) at task execution time.
- [CNCF lifecycle CloudEvents carrying workflow output (principle 13 tension)] → Mirrors
  `mankai-jobs`'s documented `Envelope`/`Outcome` exception; published under
  `mankai.workflows_dsl.lifecycle_event` with explicit redaction docs advising apps never to return
  secrets in workflow outputs.
- [The `$secrets` restriction & inline-credential ban break some portable documents] → Documented
  on the coverage page. A boot error points at the exact expression.
- [AsyncAPI and gRPC breadth vs small focused gems (principle 18 tension)] → HTTP/OpenAPI/A2A/MCP
  share JSON/HTTP in `mankai-workflows-dsl`, while gRPC and AsyncAPI broker clients stay lazy
  optional dependencies (extractable to adapter gems if needed).
- [The spec is still evolving (1.0.x released; `main` shows 1.1.0)] → Pin one released version.
  Supporting a new minor version is a change of its own, with the CTK at that tag.
- [Interpreter changes breaking open runs] → `patched?` guards and the replay corpus in CI.

## Migration Plan

A new gem. Apps list documents in config and deploy. Because `ProviderSource#start` performs zero
DB queries (principle 9), checking whether a removed document still has open runs is an explicit
CLI command (`hanami workflows dsl check`) and a lazy worker check rather than a boot-time DB query
(open runs still replay safely from their recorded history snapshot).

## Open Questions

- The exact DSL patch version to pin is decided when implementation starts, as the latest released
  1.0.x tag. That doesn't change the specs or tasks.
