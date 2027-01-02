# Spec Delta

## Purpose

Runs the DSL's `run` tasks: subflows as child workflows, and containers, scripts and shell commands
only when an app allows them for a specific document.

## ADDED Requirements

### Requirement: Subflows
`run: workflow` SHALL start the referenced document as a child workflow. With `await: true`, its
output SHALL be the child's output. With `await: false`, the child SHALL be abandoned, and the
task's output SHALL be its transformed input.

#### Scenario: A fire-and-forget subflow
- **WHEN** a task runs a subflow with `await: false`, and the parent then completes
- **THEN** the child keeps running

### Requirement: Processes are off by default
`run: container`, `script` and `shell` SHALL be rejected at boot unless the provider's `processes`
setting allows that process kind for that document type.

#### Scenario: A shell task without permission
- **WHEN** a listed document contains `run: shell`, and `processes` doesn't allow it
- **THEN** boot raises a configuration error naming the document and the task

### Requirement: Running allowed processes
Allowed processes SHALL run as activities with `stdin`, `arguments`, `environment`, and kind-specific
options, returning output according to `return` (`stdout` default, `stderr`, `code`, `all`, or
`none`). `run: shell` SHALL execute explicit argv arrays and reject shell-string commands unless
opted in per document (`allow_shell_string: true`).

#### Scenario: Returning the exit code
- **WHEN** an allowed shell task runs `["sh", "-c", "exit 3"]` (or explicit argv) with `return: code`
- **THEN** the task output is `3`

### Requirement: Process isolation & resource defaults
`Process.spawn` SHALL use `unsetenv_others: true` (never inheriting worker `ENV` secrets),
`pgroup: true` with `SIGTERM`/`SIGKILL` (or `docker rm -f`) cleanup on timeout/cancellation, and
`stdout`/`stderr` byte caps. `run: container` SHALL reject `--privileged`, host mounts, and
`--network=host` by default and enforce image allowlists and CPU/memory limits.

#### Scenario: Worker environment secrets stay isolated
- **WHEN** an allowed shell or container task inspects its environment variables
- **THEN** only explicitly declared `environment` entries are visible, never worker `ENV` secrets

### Requirement: Script languages
`run: script` SHALL support `js` and `python`, run by the configured interpreters, from `code` or a
`source` resource. Local `source` paths SHALL be confined to an explicitly configured scripts root
(rejecting path traversal), and remote `source` URLs SHALL be disabled by default unless allowlisted
with a pinned SHA-256 digest.

#### Scenario: A Python script
- **WHEN** an allowed script task runs Python code that prints `{"ok": true}`
- **THEN** with the default `return`, the task output is the string printed to stdout
