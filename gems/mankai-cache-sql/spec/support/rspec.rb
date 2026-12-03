# frozen_string_literal: true

RSpec.configure do |config|
  config.include CacheSQLSpecHelpers
  config.disable_monkey_patching!
  config.order = :random
  config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }

  config.before { DB[Mankai::Cache::SQL::Store::DEFAULT_TABLE].delete }
end
