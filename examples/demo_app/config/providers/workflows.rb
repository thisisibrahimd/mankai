# frozen_string_literal: true

require "mankai/workflows"
require "mankai/workflows/sql"

# Registers "workflows" (the client) and the workflow engine's library jobs.
Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
  configure do |config|
    config.workflows = {
      "onboarding" => "workflows.onboarding"
    }
  end
end
