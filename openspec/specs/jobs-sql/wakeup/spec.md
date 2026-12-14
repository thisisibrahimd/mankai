# jobs-sql/wakeup Specification

## Purpose
Defines how SQL workers learn that jobs are ready without waiting for their next poll, which
mechanism each database uses, and how polling remains the fallback.

## Requirements

### Requirement: Workers wake when jobs become ready
When a job becomes ready, idle worker processes whose queues match it SHALL claim it without waiting
for their polling interval, through the database's wake-up mechanism. Polling SHALL still find every
job, so a missed wake-up delays a job but never loses it.

#### Scenario: Enqueue on PostgreSQL
- **WHEN** a worker with the default `polling_interval` is idle and an app on PostgreSQL enqueues a job on its queue
- **THEN** the worker claims the job well before its next poll would have run

#### Scenario: A missed wake-up
- **WHEN** a wake-up is lost, for example while the listener reconnects
- **THEN** the job is still claimed by the next poll

### Requirement: Only matching workers wake
A wake-up SHALL name the queues of the jobs made ready, and a worker SHALL skip wake-ups for queues
it doesn't work.

#### Scenario: A job on another queue
- **WHEN** a job is enqueued on `mailers` and a worker only works `["reports"]`
- **THEN** that worker isn't woken, and keeps its fallback polling

### Requirement: Every path to ready wakes workers
Workers SHALL be woken whenever a job becomes ready: on enqueue, when a scheduled job or retry is
dispatched, when a concurrency-limited job is unblocked, when a stopping process releases its
claims, when a failed job is retried by hand, and when a paused queue with waiting jobs is resumed.

#### Scenario: A due retry
- **WHEN** a dispatcher moves a due retry to ready
- **THEN** an idle worker for that queue is woken

#### Scenario: Resuming a queue
- **WHEN** an app resumes a paused queue that has ready jobs
- **THEN** an idle worker for that queue is woken

#### Scenario: Unblocking
- **WHEN** a concurrency-limited job finishes and the next blocked job for its key becomes ready
- **THEN** an idle worker for that queue is woken

### Requirement: Wake-ups follow the transaction
A wake-up for a job made ready inside a transaction SHALL take effect only when that transaction
commits, and SHALL NOT happen if it rolls back.

#### Scenario: Enqueue inside a rolled-back transaction
- **WHEN** an app enqueues a job inside its own transaction, with `in_transaction: :join`, and the transaction rolls back
- **THEN** no worker is woken for that job

### Requirement: PostgreSQL wakes workers across processes
On PostgreSQL, jobs made ready together, such as one batch enqueue or one dispatch of due jobs, SHALL
share one notification rather than one per job. Each worker process SHALL listen on its own
connection, outside the connection pool.

#### Scenario: A batch enqueue
- **WHEN** an app enqueues 1000 jobs with one `call_many`
- **THEN** one notification is sent when the batch commits

### Requirement: SQLite wakes workers across processes
On SQLite, each worker process SHALL watch the database for commits by other connections and SHALL
query for ready jobs only after a commit, or when its fallback poll is due.

#### Scenario: Another process enqueues
- **WHEN** a web process enqueues a job in the SQLite database that a worker process uses
- **THEN** the worker claims the job within a fraction of a second

#### Scenario: An idle database
- **WHEN** nothing commits to the database
- **THEN** the worker runs no claim queries until its fallback poll is due

### Requirement: MySQL and MariaDB keep polling
On MySQL and MariaDB, worker processes SHALL find jobs made ready by other processes by polling
every `polling_interval`, as before.

#### Scenario: Enqueue from a web process on MySQL
- **WHEN** a web process enqueues a job and the worker runs in another process
- **THEN** the worker claims it on its next poll

### Requirement: Jobs made ready in the same process
On every database, a job made ready in the same process as a worker SHALL wake that worker after
commit, without a database round trip.

#### Scenario: Threaded mode on MariaDB
- **WHEN** `hanami jobs start --mode=async` runs on MariaDB and a running job enqueues another job
- **THEN** an idle worker thread in that process claims the new job without waiting for a poll

### Requirement: Fallback polling
While a worker's wake-up mechanism works, the worker SHALL poll every `fallback_polling_interval`
seconds. When the mechanism isn't available or fails, it SHALL poll every `polling_interval` until
the mechanism works again.

#### Scenario: Listener connection lost
- **WHEN** a PostgreSQL worker's listening connection drops
- **THEN** the worker polls every `polling_interval` while it reconnects, then returns to `fallback_polling_interval`

### Requirement: Turning wake-ups off
With `wakeup: :poll`, the backend SHALL open no listening or watching connections, and workers SHALL
poll every `polling_interval`. Jobs made ready in the same process SHALL still wake its workers.

#### Scenario: PgBouncer in transaction pooling mode
- **WHEN** an app sets `wakeup: :poll` because its connections go through PgBouncer in transaction mode
- **THEN** workers poll every `polling_interval` and no `LISTEN` is issued

### Requirement: Unsupported PostgreSQL adapters
On PostgreSQL with an adapter that can't listen for notifications, the backend SHALL log a warning at
boot and workers SHALL poll every `polling_interval`.

#### Scenario: A JDBC adapter
- **WHEN** the backend runs on PostgreSQL through an adapter other than `pg`
- **THEN** a warning explains that workers poll, and jobs still run
