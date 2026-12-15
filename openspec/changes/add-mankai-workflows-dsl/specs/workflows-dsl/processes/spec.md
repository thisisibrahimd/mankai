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
Allowed processes SHALL run as activities, with `stdin`, `arguments`, `environment` and the
kind's own options. Their output SHALL follow `return`: `stdout` (the default), `stderr`, `code`,
`all` or `none`.

#### Scenario: Returning the exit code
- **WHEN** an allowed shell task runs `exit 3` with `return: code`
- **THEN** the task output is `3`

### Requirement: Script languages
`run: script` SHALL support `js` and `python`, run by the configured interpreters, from `code` or a
`source` resource.

#### Scenario: A Python script
- **WHEN** an allowed script task runs Python code that prints `{"ok": true}`
- **THEN** with the default `return`, the task output is the string printed to stdout
