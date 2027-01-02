# Run your first workflow

In this tutorial, you build a durable onboarding workflow in a Hanami 3 app. The workflow sends a
welcome email through an activity, waits for an `email_verified` signal with a durable timer, and
completes or sends a reminder.

## Prerequisites

- A Hanami 3 app with `mankai-jobs` and `mankai-jobs-sql` already installed. If you have not set
  up background jobs yet, complete [Run your first background job](first-job.md) first.

## 1. Install the workflow gems

Add `mankai-workflows` and `mankai-workflows-sql` to your `Gemfile` in both the `:default` and
`:cli` groups:

```ruby
gem "mankai-workflows", group: [:default, :cli]
gem "mankai-workflows-sql", group: [:default, :cli]
```

Install the bundle, generate the workflow tables migration, and run it:

```bash
bundle install
bundle exec hanami workflows install
bundle exec hanami db migrate
```

## 2. Wire the providers

Open `config/providers/queue.rb`, require `mankai/workflows`, include the `mankai-workflows` queue
in your worker pool, and merge `Mankai::Workflows::LIBRARY_JOBS`:

```ruby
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

Create `config/providers/workflows.rb` and register your workflow allow-list:

```ruby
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

## 3. Create the base classes

Add `app/workflow.rb` and `app/activity.rb` with `# auto_register: false` so Hanami skips
registering the abstract base classes:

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

## 4. Write an activity and workflow

Put side effects in an activity under `app/activities/`:

```ruby
# app/activities/send_welcome_email.rb
# frozen_string_literal: true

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

Define the workflow under `app/workflows/`:

```ruby
# app/workflows/onboarding.rb
# frozen_string_literal: true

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

## 5. Start a worker and run the workflow

Start the existing jobs worker (workflows need no separate process):

```bash
bundle exec hanami jobs start
```

Start and signal a run from `hanami console` or an action using `Deps["workflows"]`:

```ruby
workflows = Hanami.app["workflows"]
workflows.start("onboarding", id: "user-1", name: "Ada", email: "ada@example.com")
workflows.signal("user-1", :email_verified, {by: "link"})
```

Inspect the run from the command line:

```bash
bundle exec hanami workflows show user-1
bundle exec hanami workflows history user-1
```

## Next steps

- Learn how to structure workflows in [Define and start workflows](../../guides/workflows/define.md).
- Test workflows without real sleeps in [Test workflows and replay histories](../../guides/workflows/testing.md).
- Understand how replay works in [How workflows work](../../explanation/workflows.md).
