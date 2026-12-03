# frozen_string_literal: true

require "mankai/jobs"
require "mankai/jobs/sql"

# Registers "queue.enqueuer", "queue.backend", "queue.runner", "queue.builder" and "queue.registry".
# Jobs are resolved from the "jobs" namespace (app/jobs/), and from slices ("admin:jobs.import").
Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend =
      if Hanami.env?(:test)
        :memory
      else
        Mankai::Jobs::SQL.backend(
          workers: [{queues: ["default", "mailers"], threads: 3, polling_interval: 0.1}],
          dispatchers: [{polling_interval: 1}]
        )
      end
    config.capture_locale = true
    config.recurring = Mankai::Jobs::Recurring.load_yaml(
      File.join(Hanami.app.root, "config/recurring.yml"), env: Hanami.env
    )
  end
end
