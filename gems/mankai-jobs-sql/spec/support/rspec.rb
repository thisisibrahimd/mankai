# frozen_string_literal: true

RSpec.configure do |config|
  config.include SQLSpecHelpers
  config.disable_monkey_patching!
  config.order = :random

  config.before do
    Mankai::Jobs::SQL::Tables.new.to_h.values.reverse_each { |table| DB[table].delete }
  end
end
