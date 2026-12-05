# frozen_string_literal: true

RSpec.configure do |config|
  config.include SQLSocketsSpecHelpers
  config.disable_monkey_patching!
  config.order = :random
  config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }
end
