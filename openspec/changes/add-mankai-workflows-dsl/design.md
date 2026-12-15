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
| Durable progress, statuses, errors | history, replay, CNCF statuses, `Error` | 1 |
| `wait`, workflow `timeout` | `sleep`, `execution_timeout` | 1 |
| calls, processes | activities, retry policy, timeouts, queues | 1 |
| `$workflow.*`, `$task.startedAt`, jq `now` | `info`, deterministic `now` | 1 |
| `fork`, `compete` | `async`, `wait_all`, `wait_any(cancel_rest:)` | 2 |
| task `timeout` | `with_timeout` | 2 |
| `try` with `retry` | `retrying` | 2 |
| `run: workflow` | child workflows, parent-close policies | 2 |
| suspend and resume | suspension | 2 |
| long documents | continue-as-new | 2 |
| `task.*` events | `notify` | 2 |
| interpreter upgrades | `patched?` | 2 |
| `listen`, correlation, `emit`, `schedule` | events, subscriptions, pluggable matchers, schedules | 3 |

### Document identity and snapshots

- The type name is the `definitions` key.
- `document.namespace`, `name` and `version` are used only to resolve subflows.
- `WorkflowStarted` stores the compiled document (JSON) and its SHA-256 digest. The interpreter
  rebuilds the tree from the snapshot, never from the file, so editing a file changes only new runs.
- Continue-as-new carries the snapshot forward.

### The interpreter's state

The state is a position (a JSON Pointer into the tree, plus `for` and `fork` frames), `$context`,
the current task's input, and the workflow metadata. All of it is JSON, which is what makes
automatic continue-as-new possible: when `info.continue_as_new_suggested` is true, at the next
task boundary the interpreter calls `continue_as_new(state:)`.

### Interpreter upgrades are versioned

A gem release that changes the commands the interpreter issues for a given document is guarded
with `patched?`. CI replays a corpus of recorded document histories from earlier releases.

### jq

- **Binding:** behind one `Expressions` class. The candidates are the `jq` gem (libjq, 2026,
  security-focused) and `ruby-jq` (libjq, older but widely used). The choice is made in task 2.1
  by the spec's result rules and support for host-defined functions; the other stays a fallback.
- **`now`:** the deterministic `now` is supplied as a host-defined function, without altering the
  author's expression text.
- **Disabled builtins:** `env`, `$ENV`, `input`, `inputs` and `input_filename` are undefined.
- **Caching:** compiled programs are cached per document digest.

### Secrets

- **The spec's availability table** allows `$secrets` in task definitions, `input.from`,
  `output.as` and `export.as`. Any of those, except call and process arguments, would write the
  secret into history.
- **Mankai is stricter:** `$secrets` may appear only in expressions evaluated inside a call or
  process activity (`with`, `endpoint`, `headers`, authentication, process environment and
  arguments).
- **Enforcement:** the loader checks this statically, by finding `$secrets` in each expression's
  parsed form, and rejects other uses at boot. This deviation is listed on the coverage page.
- **Source:** secrets come from an explicit map of names to Hanami settings keys.

### Custom functions and protocols

- **Built-in protocol calls** are activities shipped by the gem, under `activities.mankai_dsl.*`,
  registered by its provider.
- **App functions** map explicitly: `functions: {"chargeCard" => "activities.charge_card"}`.
- **Order of protocols:**
  1. HTTP and OpenAPI first, since they're the most used.
  2. Then A2A and MCP, which are JSON-RPC over HTTP.
  3. Then gRPC (`grpc` gem, dynamic descriptors) and AsyncAPI. AsyncAPI ships one binding per
     protocol: Kafka, AMQP and MQTT, each behind an optional gem.

### Processes

- Disabled unless allowed per document type and per kind: `processes: {"etl" => [:script]}`.
- Containers run through the `docker` or `podman` CLI on the worker.
- Scripts run through the configured `node` and `python` executables.
- Shell commands use `Process.spawn` with an argument array, never a shell string, when
  `arguments` are given.

### Lifecycle events

These come from core notifications plus `notify` from the interpreter. A subscriber in this gem
builds CloudEvents, with the source set to the document's qualified name, and publishes them to
the bus and optionally the intake.

### Conformance

- The CTK features are vendored from the specification repository at the pinned DSL tag.
- They run with `cucumber` as a development dependency.
- Each feature's tag is mapped to the coverage table, so unimplemented features are skipped
  explicitly, never silently.

## Risks / Trade-offs

- [A native libjq dependency] → Install docs for macOS, Debian and Alpine. A boot check reports a
  missing library clearly.
- [The `$secrets` restriction breaks some portable documents] → Documented on the coverage page.
  A boot error points at the exact expression.
- [AsyncAPI and gRPC breadth] → Shipped last, each in an optional gem, so most apps never install
  them.
- [The spec is still evolving (1.0.x released; `main` shows 1.1.0)] → Pin one released version.
  Supporting a new minor version is a change of its own, with the CTK at that tag.
- [Interpreter changes breaking open runs] → `patched?` guards and the replay corpus in CI.

## Migration Plan

A new gem. Apps list documents in config and deploy. Removing a document from config while runs
are open is refused at boot, unless `allow_orphaned_runs: true` is set, so open runs never lose
their type.

## Open Questions

- The exact DSL patch version to pin is decided when implementation starts, as the latest released
  1.0.x tag. That doesn't change the specs or tasks.
