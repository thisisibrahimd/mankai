# frozen_string_literal: true

require "json"
require "pathname"
require "mankai/workflows/sql"
require "mankai/workflows/testing"
require "mankai/workflows/testing/store_examples"
require "mankai/workflows/testing/store_contract"

SPEC_ROOT = Pathname(__dir__)

# database.rb connects and migrates first; other helpers may use DB.
require SPEC_ROOT.join("support", "database").to_s
Dir[SPEC_ROOT.join("support", "**", "*.rb")].sort.each { |file| require file }

RSpec.configure do |config|
  config.before do
    tables = Mankai::Workflows::SQL::Tables.new
    %i[search updates timers activities events open_runs runs].each do |name|
      DB[tables[name]].delete
    end
  end
end
