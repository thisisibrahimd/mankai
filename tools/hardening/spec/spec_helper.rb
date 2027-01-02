# frozen_string_literal: true

require "sequel"

require "mankai/id"
require "mankai/cache"
require "mankai/cache/sql"
require "mankai/jobs"
require "mankai/jobs/sql"
require "mankai/sockets"
require "mankai/sockets/sql"
require "mankai/workflows"
require "mankai/workflows/testing"
require "mankai/workflows/sql"

require_relative "../lib/mankai/hardening/adversarial_inputs"
require_relative "../lib/mankai/hardening/probes"
require_relative "../lib/mankai/hardening/sql_sandbox"

# Keep default Sequel timezone neutral to the host (timezone specs explicitly test nil vs :utc).
Sequel.database_timezone = :utc
Sequel.application_timezone = :utc

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end

  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end

  config.order = :random
  Kernel.srand config.seed
end
