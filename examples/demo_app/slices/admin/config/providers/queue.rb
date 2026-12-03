# frozen_string_literal: true

require "mankai/jobs"

# The admin slice's own enqueuer. Its jobs are stored as "admin:jobs.<name>", and it shares the
# app's backend, so the app's workers run them.
Admin::Slice.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
  configure do |config|
    config.backend = Hanami.app["queue.backend"]
  end
end
