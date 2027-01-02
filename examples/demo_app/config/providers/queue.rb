# frozen_string_literal: true

require "mankai/jobs"
require "mankai/jobs/sql"
require "mankai/workflows"

# Registers "queue.enqueuer", "queue.backend", "queue.runner", "queue.builder" and "queue.registry".
# Jobs are resolved from the "jobs" namespace (app/jobs/), and from slices ("admin:jobs.import").
#
# Outside tests, jobs are stored in the app's database and run by `hanami jobs start` (the
# `worker` line in Procfile.dev, so `bin/dev` runs it).
Hanami.app.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend =
      if Hanami.env?(:test)
        :memory
      else
        Mankai::Jobs::SQL.backend(
          workers: [{queues: ["mankai-workflows", "default", "mailers"], threads: 3, polling_interval: 0.1}],
          dispatchers: [{polling_interval: 0.2}]
        )
      end
    config.capture_locale = true
    config.library_jobs = config.library_jobs.merge(Mankai::Workflows::LIBRARY_JOBS)
    config.recurring = Mankai::Jobs::Recurring.load_yaml(
      File.join(Hanami.app.root, "config/recurring.yml"), env: Hanami.env
    )
  end

  # Job events are registered once this provider has started, so subscribe here.
  after(:start) do
    target["notifications"].subscribe(:"mankai.jobs.fail") do |event|
      envelope = event[:envelope]
      target["logger"].error("Job #{envelope.job} (#{envelope.id}) failed: #{event[:outcome].error&.message}")
    end
  end
end
