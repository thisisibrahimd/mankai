# mankai-workflows

Durable, event-sourced workflows for Hanami 3 and plain Ruby applications, built on top of
`mankai-jobs`.

Write long-running multi-step flows as normal Ruby methods with activities, durable timers,
signals, queries, and graceful cancellation. Workflow tasks, activities, timers, watchdogs, and
cleanup all run inside the existing `hanami jobs start` worker processes—no extra daemon or
external workflow server is required.

## Requirements

- Ruby 3.3 or later
- `mankai-jobs` (`~> 0.2`)
- Hanami 3.0 or later (optional; works standalone with `dry-system` or plain Ruby)

## Installation

Add `mankai-workflows` and a store adapter (such as `mankai-workflows-sql`) to your `Gemfile`.
Include the `:cli` group so `hanami workflows ...` commands are available:

```ruby
gem "mankai-jobs", group: [:default, :cli]
gem "mankai-jobs-sql", group: [:default, :cli]
gem "mankai-workflows", group: [:default, :cli]
gem "mankai-workflows-sql", group: [:default, :cli]
```

Generate the SQL tables migration and print the setup snippets:

```bash
bundle exec hanami workflows install
bundle exec hanami db migrate
```

## Hanami setup

1. Add the workflow engine's library jobs to `config/providers/queue.rb` and include the
   `mankai-workflows` queue in your workers:

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"
require "mankai/workflows"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend =
      if Hanami.env?(:test)
        :memory
      else
        Mankai::Jobs::SQL.backend(
          workers: [{queues: ["mankai-workflows", "default"], threads: 4}],
          dispatchers: [{polling_interval: 1}]
        )
      end
    config.library_jobs = config.library_jobs.merge(Mankai::Workflows::LIBRARY_JOBS)
  end
end
```

2. Register the `workflows` provider in `config/providers/workflows.rb`:

```ruby
# config/providers/workflows.rb
require "mankai/workflows"
require "mankai/workflows/sql"

Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
  configure do |config|
    config.workflows = {
      "onboarding" => "workflows.onboarding"
    }
  end
end
```

3. Create base classes with `# auto_register: false` so Hanami does not register abstract base
   classes in the container:

```ruby
# app/workflow.rb
# auto_register: false
# frozen_string_literal: true

require "mankai/workflows"

module MyApp
  class Workflow < Mankai::Workflows::Workflow
  end
end
```

```ruby
# app/activity.rb
# auto_register: false
# frozen_string_literal: true

require "mankai/workflows"

module MyApp
  class Activity < Mankai::Workflows::Activity
  end
end
```

## Defining workflows and activities

Keep side effects (database writes, HTTP calls, email delivery) inside activities, and keep
workflows deterministic. Workflows may use `activity`, `activity!`, `sleep`, `wait_for`,
`wait_for_any`, `shielded`, `now`, `random`, `uuid`, `ulid`, and `side_effect`.

```ruby
# app/activities/send_welcome_email.rb
module MyApp
  module Activities
    class SendWelcomeEmail < MyApp::Activity
      include Deps["mailers.welcome"]

      def call(name:, email:)
        welcome.deliver(name: name, email: email)
        {"sent_to" => email}
      end
    end
  end
end
```

```ruby
# app/workflows/onboarding.rb
module MyApp
  module Workflows
    class Onboarding < MyApp::Workflow
      input_schema do
        required(:name).filled(:string)
        required(:email).filled(:string)
      end

      signal :email_verified
      query :stage do
        @stage || "starting"
      end

      def run(name:, email:)
        @stage = "welcoming"
        activity!("activities.send_welcome_email", name: name, email: email)

        @stage = "awaiting_verification"
        verified = wait_for(:email_verified, timeout: 86_400)
        return {"status" => "timed_out"} if verified.nil?

        @stage = "verified"
        {"status" => "verified", "by" => verified.data["by"]}
      end
    end
  end
end
```

## Client and handle API

Inject `Deps["workflows"]` into actions, operations, or jobs:

```ruby
handle = workflows.start("onboarding", id: "user-42", name: "Ada", email: "ada@example.com").value!
workflows.signal("user-42", :email_verified, {by: "link"})
workflows.update("user-42", :add_note, data: {text: "VIP"}, wait: 10)
workflows.fetch_update("upd_01...")
workflows.query("user-42", :stage)         # => Success("verified")
workflows.describe("user-42")              # => Success(#<Mankai::Workflows::RunDescription ...>)
workflows.history("user-42")               # => Success([#<Mankai::Workflows::HistoryEvent ...>, ...])
workflows.list(type: "onboarding", where: {"tier" => "pro"}, limit: 25)
workflows.suspend("user-42")
workflows.resume("user-42")
workflows.complete_activity(token, {"paid" => true})
workflows.fail_activity(token, Mankai::Workflows::Problem.runtime(detail: "Declined"))
workflows.cancel("user-42", reason: "user requested cancellation")
workflows.terminate("user-42", reason: "operator intervention")
workflows.retry("user-42")
```

All expected outcomes return `Dry::Monads::Result` (`Success` or `Failure`).

## Configuration reference

Every `ProviderSource` setting and its default:

| Setting | Default | Description |
|---|---|---|
| `workflows` | `{}` | Explicit allow-list mapping workflow type names (`String`) to container keys (`String`). |
| `activities_namespace` | `"activities"` | Container namespace prefix under which activities must live. |
| `queue` | `"mankai-workflows"` | Default queue for workflow tasks, timers, watchdogs, and cleanup jobs. |
| `task_priority` | `-10` | Default job priority for workflow tasks (lower runs earlier). |
| `queue_provider` | `"queue"` | Name of the `mankai-jobs` provider (`"queue.backend"`, `"queue.enqueuer"`, `"queue.registry"`). |
| `store` | `nil` | Optional custom store object implementing the store contract (`Mankai::Workflows::Store::REQUIRED_METHODS`). |
| `table_prefix` | `"workflow_"` | Table name prefix passed to `mankai-workflows-sql` when using the SQL backend. |
| `id_delimiter` | `"_"` | Delimiter separating ID prefixes (`run`, `wf`, `sig`, `upd`) from ULIDs (0 to 8 chars). |
| `guard_calls` | `nil` (`true` in Hanami `development`/`test`, `false` otherwise) | Enables the thread-scoped `TracePoint` illegal-call guard during replay. |
| `retention` | `2_592_000` (30 days) | Retention period in seconds for closed runs deleted by `mankai.workflows.cleanup`. |
| `history_warn_events` | `10_000` | Event count threshold that publishes `mankai.workflows.history.large`. |
| `history_max_events` | `50_000` | Hard event count ceiling above which a run faults with `history_too_large`. |
| `codec` | `Mankai::Workflows::Codec::IDENTITY` | Stateless, thread-safe payload codec (`#encode` / `#decode`) applied to stored payloads. |
| `search_attributes` | `{}` | Declared typed search attributes (`{name => :string \| :integer \| :time \| :boolean}`). |
| `client_interceptors` | `[]` | Ordered stateless interceptors (`call(ctx) { \|c\| ... }`) around client calls. |
| `workflow_interceptors` | `[]` | Ordered stateless interceptors around workflow task executions. |
| `activity_interceptors` | `[]` | Ordered stateless interceptors around activity attempt executions. |
| `max_concurrent_futures` | `100` | Maximum concurrent in-flight `async` futures per workflow run. |
| `max_child_depth` | `16` | Maximum nested child workflow depth. |
| `max_continuations` | `1_000` | Maximum chained `continue_as_new` runs per workflow ID. |
| `max_carried_signals` | `1_000` | Maximum unconsumed signals carried across a `continue_as_new` transition. |
| `continue_as_new_threshold` | `5_000` | History event count threshold where `info.continue_as_new_suggested` turns `true`. |
| `max_update_wait` | `60.0` | Maximum wait budget in seconds for synchronous `Client#update` polling. |
| `app_container` | `nil` | Parent container when registering in a slice that shares the app's jobs provider. |
| `logger_key` | `"logger"` | Container key for an optional structured or stdlib logger. |
| `notifications_key` | `"notifications"` | Container key for an optional `dry-monitor` notifications bus. |
| `clock` | `-> { Time.now.utc }` | Callable returning the current UTC `Time`. |

## Notifications

When `notifications` is registered in the container, `prepare` registers all 19 events up front
so subscribers can attach before `start`. Payloads contain only operational metadata (never raw
workflow inputs, activity payloads, signal data, or secrets), and durations are measured with
`Process::CLOCK_MONOTONIC`:

| Event | When published |
|---|---|
| `mankai.workflows.workflow.started` | After a new workflow run commits. |
| `mankai.workflows.workflow.completed` | After a workflow run completes cleanly. |
| `mankai.workflows.workflow.faulted` | After a workflow run faults. |
| `mankai.workflows.workflow.cancelled` | After a workflow run closes as cancelled or terminated. |
| `mankai.workflows.workflow.suspended` | After an open run is suspended. |
| `mankai.workflows.workflow.resumed` | After a suspended run is resumed. |
| `mankai.workflows.workflow.status_changed` | When a run transitions between statuses. |
| `mankai.workflows.activity.scheduled` | When a workflow schedules an activity task. |
| `mankai.workflows.activity.started` | When an activity worker claims an attempt. |
| `mankai.workflows.activity.retried` | When a failed activity attempt schedules a retry. |
| `mankai.workflows.activity.completed` | After an activity attempt succeeds. |
| `mankai.workflows.activity.faulted` | After an activity exhausts retries or fails permanently. |
| `mankai.workflows.activity.timed_out` | When an activity exceeds its schedule-to-start, start-to-close, schedule-to-close, or heartbeat timeout. |
| `mankai.workflows.activity.cancelled` | When a pending or running activity is cancelled. |
| `mankai.workflows.signal.received` | After a signal commits to an open run. |
| `mankai.workflows.timer.fired` | After a durable timer fires and wakes its workflow. |
| `mankai.workflows.non_determinism` | When replay detects a command mismatch against recorded history. |
| `mankai.workflows.history.large` | Once per run when event count exceeds `history_warn_events`. |
| `mankai.workflows.custom` | After commit when workflow code calls `notify(name, payload)` (never on replay). |

## Testing

Use `Mankai::Workflows::Testing::Environment` for fast, deterministic tests with virtual time
skipping (`advance_time`, `advance_to`), activity stubbing (`stub_activity`), and zero `sleep`:

```ruby
require "mankai/workflows/testing"

env = Mankai::Workflows::Testing::Environment.new(
  workflows: {"onboarding" => MyApp::Workflows::Onboarding},
  activities: {"activities.send_welcome_email" => MyApp::Activities::SendWelcomeEmail}
)

handle = env.start("onboarding", id: "u-1", name: "Ada", email: "ada@example.com").value!
env.advance_time(86_401)
env.describe(handle.workflow_id).value!.result # => {"status" => "timed_out"}

# Verify backward compatibility against a recorded or exported JSON history:
expect(env.history("u-1").value!).to be_replayable_by(MyApp::Workflows::Onboarding)
```

Minitest users can include `Mankai::Workflows::Testing::Matchers` for `assert_replayable_by`.

## CLI commands

| Command | Description |
|---|---|
| `hanami workflows install` | Writes an editable, idempotent SQL migration (`--upgrade` for the Phase 2 upgrade migration) and prints setup snippets without modifying `config/`. |
| `hanami workflows list` | Lists runs newest-first (`--type`, `--status`, `--limit`, `--after`). |
| `hanami workflows show WORKFLOW_ID` | Prints JSON details for the latest run of `WORKFLOW_ID`. |
| `hanami workflows history WORKFLOW_ID` | Prints history events (`--run-id` optional). |
| `hanami workflows export WORKFLOW_ID` | Exports history JSON in the `Testing.replay` format. |
| `hanami workflows suspend WORKFLOW_ID` | Suspends an open workflow run. |
| `hanami workflows resume WORKFLOW_ID` | Resumes a suspended workflow run and releases held activities. |
| `hanami workflows cancel WORKFLOW_ID` | Requests graceful cancellation (`--reason` optional). |
| `hanami workflows terminate WORKFLOW_ID` | Immediately terminates an open run (`--reason` optional). |
| `hanami workflows retry WORKFLOW_ID` | Starts a new run for a closed workflow ID (`--input` accepts a strict JSON object). |

## Standalone Ruby usage

`mankai-workflows` has no runtime dependency on Hanami. You can run it directly with
`dry-system` and `mankai-jobs`:

```ruby
require "dry/system"
require "mankai/jobs"
require "mankai/workflows"

class HelloWorkflow < Mankai::Workflows::Workflow
  def run(name:)
    {"greeting" => "Hello, #{name}!"}
  end
end

class App < Dry::System::Container
  register("workflows.hello", HelloWorkflow.new)

  register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
    configure do |config|
      config.backend = :memory
      config.library_jobs = config.library_jobs.merge(Mankai::Workflows::LIBRARY_JOBS)
    end
  end

  register_provider(:workflows, from: :mankai_workflows) do
    configure do |config|
      config.workflows = {"hello" => "workflows.hello"}
    end
  end
end

App.start(:queue)
App.start(:workflows)

handle = App["workflows"].start("hello", id: "h-1", name: "Ada").value!
App["queue.backend"].drain
App["workflows"].describe(handle.workflow_id).value!.result # => {"greeting" => "Hello, Ada!"}
```

## Custom store adapters

Supply any plain Ruby object via `config.store` that implements every method listed in
`Mankai::Workflows::Store::REQUIRED_METHODS` (checked by `Mankai::Workflows::Store.missing_methods`).
Verify your adapter against the shared contract suites:

- RSpec: `require "mankai/workflows/testing/store_examples"` (`it_behaves_like "a mankai-workflows store"`)
- Minitest: `require "mankai/workflows/testing/store_contract"` (`include Mankai::Workflows::Testing::StoreContract`)

## License

MIT. See [LICENSE](https://github.com/thisisibrahimd/mankai/blob/main/gems/mankai-workflows/LICENSE).
