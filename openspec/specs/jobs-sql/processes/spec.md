# jobs-sql/processes Specification

## Purpose

Defines the processes `hanami jobs start` runs for the SQL backend: workers, dispatchers,
schedulers and the supervisor that keeps them alive.

## Requirements

### Requirement: Supervisor
The supervisor SHALL fork the other processes, or run them as threads with `--mode=async`, and
SHALL replace any that exit. TERM and INT SHALL stop it gracefully, and QUIT immediately.

#### Scenario: A worker exits
- **WHEN** a worker process exits unexpectedly
- **THEN** the supervisor starts a replacement

### Requirement: Orphaned children stop
Each child process SHALL check the supervisor's PID, and stop when the supervisor is gone.

#### Scenario: Killing the supervisor
- **WHEN** the supervisor receives `kill -9`
- **THEN** its children finish their running jobs, deregister and exit

### Requirement: Dispatchers
Dispatchers SHALL move due scheduled jobs, including retries, to ready, run concurrency
maintenance, and apply retention.

#### Scenario: A due retry
- **WHEN** a retry's scheduled time passes
- **THEN** a dispatcher moves it to ready within its polling interval

### Requirement: Schedulers
When there are recurring tasks and `scheduler` is true, a scheduler SHALL run and enqueue them.

#### Scenario: No recurring tasks
- **WHEN** the app defines no recurring tasks
- **THEN** no scheduler process runs

### Requirement: Heartbeats and pruning
Processes SHALL register and send heartbeats every `heartbeat_interval` seconds. Processes without a
heartbeat for `alive_threshold` seconds SHALL be pruned.

#### Scenario: A lost host
- **WHEN** a worker's host disappears
- **THEN** after `alive_threshold` seconds its process row is pruned

### Requirement: Booting before forking
`hanami jobs start` SHALL boot the app before forking, unless `--prepare` is given.

#### Scenario: Shared memory
- **WHEN** the supervisor forks workers after boot
- **THEN** the children share the booted app's memory
