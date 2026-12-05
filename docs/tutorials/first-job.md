# Run your first background job

In this tutorial, you add background jobs to a Hanami app, enqueue a job from the console, and watch
a worker run it. You don't need experience with background job libraries. Allow about 15 minutes.

You'll use the SQL backend, so the job is stored in your database and survives the trip from the
console to a separate worker process. The in-memory backends can't do that: they run jobs inside the
process that enqueued them, and `hanami jobs start` doesn't work with them.

## Before you begin

You need:

- A Hanami 3 app with a configured database. These steps use the app's existing database.
- The app boots with `bin/dev` and `bundle exec hanami console`.
- PostgreSQL, MySQL 8+, MariaDB 10.6+, or SQLite. On MySQL and MariaDB, add `fractional_seconds=true`
  to the database URL first. On SQLite, read the
  [SQLite notes in the Jobs SQL reference](../jobs-sql/index.md).

Run all commands from the app root. The examples use `Bookshelf` as the app module; replace it with
your app's module.

## Step 1: Add the gems

Add the jobs gems to your `Gemfile`:

```ruby
# Gemfile
gem "mankai-jobs", group: [:default, :cli]
gem "mankai-jobs-sql", group: [:default, :cli]
```

`:default` loads the gems in your app. The `hanami` command loads only gems in the `:cli` group, so
listing them there adds the `hanami jobs` commands; the command code loads only under `hanami`, never
in the web process. Install the bundle:

```bash
bundle install
```

## Step 2: Create a base job class

Create `app/job.rb`. Every job inherits from it, the same way actions inherit from `app/action.rb`:

```ruby
# app/job.rb
# auto_register: false
require "mankai/jobs"

module Bookshelf
  class Job < Mankai::Jobs::Job
  end
end
```

The `auto_register: false` comment stops Hanami from registering the base class as a job.

## Step 3: Register the queue provider

Create `config/providers/queue.rb`:

```ruby
# config/providers/queue.rb
require "mankai/jobs"
require "mankai/jobs/sql"

Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend = Hanami.env?(:test) ? :memory : Mankai::Jobs::SQL.backend
  end
end
```

This registers `queue.enqueuer`, `queue.backend`, `queue.runner`, `queue.builder` and
`queue.registry`. Tests use the memory backend, where jobs wait until the test drains them. Every
other environment uses the SQL backend.

The provider is named `queue`, not `jobs`, so its components can't be mistaken for jobs.

## Step 4: Write a job

Create `app/jobs/log_signup.rb`:

```ruby
# app/jobs/log_signup.rb
module Bookshelf
  module Jobs
    class LogSignup < Bookshelf::Job
      include Deps["logger"]

      def call(user_id:)
        logger.info("New signup: #{user_id}")
        Success()
      end
    end
  end
end
```

The container key is `"jobs.log_signup"`: the `jobs` namespace plus the file name. Like any
component, the job gets its collaborators through `Deps`. `#call` receives the keyword arguments you
enqueue. Return `Success()` when the job finishes; return a `Failure` or
raise to let the retry rules handle it.

## Step 5: Create the jobs tables

Generate the migrations and run them:

```bash
bundle exec hanami jobs install
bundle exec hanami db migrate
```

`jobs install` writes two migrations into `config/db/migrate/`,
`<timestamp>_create_mankai_jobs_tables.rb` and `<timestamp>_add_mankai_jobs_controls.rb`. It is
safe to run again after you upgrade the gem: it adds only the migrations your app doesn't have yet.

## Step 6: Enqueue the job

Open a console:

```bash
bundle exec hanami console
```

Enqueue one job:

```ruby
result = Hanami.app["queue.enqueuer"].call("jobs.log_signup", {user_id: 123})
result.success? # => true
envelope = result.value!
envelope.job    # => "jobs.log_signup"
```

If the result is a failure, the first value names the problem:

| Failure | Cause |
|---|---|
| `:unknown_job` | The key doesn't resolve. Check the file name and namespace. |
| `:invalid_args` | The job's contract rejected the arguments. |
| `:unserializable_args` | An argument doesn't survive a JSON round trip. Pass ids, not records. |
| `:backend_error` | The database rejected the write. Check the database connection and migrations. |

Arguments must be plain JSON values by default. Pass `user_id: 123`, not a `User` object.

## Step 7: Start a worker

In a second terminal, start the worker processes:

```bash
bundle exec hanami jobs start
```

The supervisor starts workers, a dispatcher and, when you define recurring tasks, a scheduler. The
worker claims the pending job and runs it. Look for this line in the worker's output:

```text
New signup: 123
```

Stop the worker with <kbd>Ctrl</kbd>+<kbd>C</kbd>. Stopping is graceful: a running job gets a few
seconds to finish, and the rest stay in the database for the next start.

## Step 8: Run the worker with the app

Jobs run only while `hanami jobs start` runs. So that you don't forget it, start it with the web
server. Add a `worker` line to `Procfile.dev`, which `bin/dev` reads:

```text
# Procfile.dev
web: bundle exec hanami server
worker: bundle exec hanami jobs start
```

Run `bin/dev`. Its output now shows lines from both `web` and `worker`. In production, run the same
command as its own process, beside the web server.

## Step 9: Enqueue from an action

In a real app, enqueue from the code that handles the event. Inject the enqueuer:

```ruby
# app/actions/signups/create.rb
module Bookshelf
  module Actions
    module Signups
      class Create < Bookshelf::Action
        include Deps["queue.enqueuer", "repos.user_repo"]

        def handle(request, response)
          user = user_repo.create(request.params[:user])
          result = enqueuer.call("jobs.log_signup", {user_id: user.id})

          if result.success?
            response.redirect_to("/welcome")
          else
            response.status = 500
            response.body = "Could not enqueue job: #{result.failure.first}"
          end
        end
      end
    end
  end
end
```

Enqueuing returns a `Result`, so a failure doesn't raise inside the action. Decide what the user
sees when enqueuing fails; silently dropping the job is usually wrong.

## Verify your work

Check each item:

- Enqueuing returned `Success`.
- `bundle exec hanami jobs start` logged `New signup: 123`.
- `bin/dev` starts both `web` and `worker`.
- `Hanami.app["queue.backend"].counts` shows a finished job (the SQL backend keeps finished jobs by
  default).

If the job didn't run, confirm the worker is running in the same environment and points at the same
database as the console.

## What's next

- Read the [jobs guide](../guides/jobs/overview.md) for the full lifecycle and backend model.
- Make jobs safe to run twice: [Delivery guarantees](../jobs-sql/index.md#delivery-guarantees-and-gotchas).
- Add retries, timeouts and uniqueness: [Job settings](../jobs/index.md#job-settings).
- Test enqueuing and performing: [Testing](../jobs/index.md#testing).
- Run jobs in a slice: [Slices](../jobs/index.md#slices).
- Read the full [jobs reference](../jobs/index.md).
