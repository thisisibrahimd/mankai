# Testing jobs

Jobs are components, so you can test them without a worker or a queue. This page covers unit tests,
enqueue assertions and draining the memory backend.

## Use the memory backend in tests

Configure the test environment with `:memory`:

```ruby
# config/providers/queue.rb
config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend
```

Jobs wait in memory until the test drains them. Nothing is persisted and nothing runs in the
background, so a test controls when work happens.

## Test a job directly

Resolve the job and call it. This is the fastest way to test the work:

```ruby
# spec/jobs/send_welcome_spec.rb
RSpec.describe Bookshelf::Jobs::SendWelcome do
  subject(:job) { Hanami.app["jobs.send_welcome"] }

  it "delivers a welcome email" do
    expect(job.call(user_id: 1)).to be_success
  end

  it "fails with :user_missing for an unknown user" do
    expect(job.call(user_id: 0)).to eq(Dry::Monads::Failure(:user_missing))
  end
end
```

Because the job is a component, `Deps` collaborators resolve as they do in the app. Stub the mailer
or repository in the usual way.

Calling the job runs only `#call`, so you get its raw result. Contracts, callbacks and rules such as
`discard_on :user_missing` apply when a runner runs the job; use `perform_enqueued_jobs` (below) to
test those.

## Include the test helpers

Require the helpers and include them in RSpec:

```ruby
# spec/spec_helper.rb
require "mankai/jobs/testing"

RSpec.configure do |config|
  config.include Mankai::Jobs::Testing
  config.before { jobs_backend.clear }
end
```

`jobs_backend` is the app's `queue.backend`, which must be the memory backend. Clear it between
tests so one test never sees another test's jobs. If your provider has another name, override the
method:

```ruby
def jobs_backend = Hanami.app["jobs_queue.backend"]
```

## Assert that code enqueued a job

```ruby
expect { post "/signup", email: "ada@example.com" }
  .to enqueue_job("jobs.send_welcome").with(user_id: 1).on_queue("mailers").once

expect(jobs_backend).to have_enqueued_job("jobs.send_welcome").at(Time.now..Time.now + 60)
```

`enqueue_job` looks only at what the block enqueued. `have_enqueued_job` looks at everything enqueued
since the backend was last cleared. Use them in request specs to verify that an action enqueues the
job without running it. Both take these chains:

| Chain | Matches |
|---|---|
| `.with(user_id: 1)` | Exactly these arguments, as stored. Give every argument, not a subset. |
| `.on_queue("mailers")` | The queue, as stored. With a `queue_prefix`, give the prefixed name (`"staging_mailers"`). |
| `.with_priority(5)` | The priority. |
| `.at(time)` | The scheduled time, within a millisecond, or a `Range` of times. |
| `.once`, `.twice`, `.exactly(n)` | How many matching jobs. Without one, at least one. |

```ruby
expect { post "/reports", id: 7 }
  .to enqueue_job("jobs.build_report").with(report_id: 7).with_priority(10).exactly(1)

expect { post "/signup", email: "ada@example.com" }.not_to enqueue_job("jobs.send_digest")
```

## Run enqueued jobs

```ruby
perform_enqueued_jobs do
  post "/signup", email: "ada@example.com"
end
```

`perform_enqueued_jobs` runs what the block enqueues, then what those jobs enqueue. Without a block,
it runs every due job. Both return the outcomes:

```ruby
outcomes = perform_enqueued_jobs
outcomes.map(&:status) # => [:succeeded]

jobs_backend.drain     # the same, on the backend
jobs_backend.enqueued  # the envelopes still waiting
jobs_backend.failed    # the outcomes of jobs that failed
```

Jobs scheduled for later (`wait:`, `at:`, or a retry after its backoff) aren't due yet. Pass `now:`
to run them:

```ruby
enqueuer.call("jobs.send_reminder", {user_id: 1}, wait: 3600)
perform_enqueued_jobs(now: Time.now + 3600)
```

## Minitest

```ruby
include Mankai::Jobs::Testing::Assertions # includes Mankai::Jobs::Testing

assert_enqueued_job("jobs.send_welcome", {user_id: 1}, queue: "mailers") do
  post "/signup", email: "ada@example.com"
end

assert_enqueued_job("jobs.send_welcome", priority: 0, at: Time.now..Time.now + 60, count: 1)
assert_enqueued_jobs(2) { ... }
assert_enqueued_jobs(1, "jobs.send_welcome") { ... }
assert_no_enqueued_jobs("jobs.send_welcome") { ... }
```

Without a block, the assertions look at everything enqueued since the backend was last cleared.

## Slices

Resolve the slice's enqueuer and backend explicitly:

```ruby
let(:enqueuer) { Admin::Slice["queue.enqueuer"] }

expect { enqueuer.call("jobs.import", {name: "Ada"}) }
  .to enqueue_job("admin:jobs.import").with(name: "Ada")
```

The slice stores keys like `admin:jobs.import`, and the shared runner resolves them.

## What to test

- The job's work: success, failure, discard and retry paths.
- The action or operation that enqueues: key, arguments, queue and timing.
- The contract: missing and invalid arguments.
- Uniqueness, if the job relies on it.

You don't need to test the backend itself; the gems' specs cover that.

## Next

- [Reliability and operations](reliability-and-operations.md): retries, uniqueness and workers.
- [Jobs reference](../../jobs/index.md#testing): the full testing API.
- [Jobs SQL](../sql/jobs.md): testing against the SQL backend.
