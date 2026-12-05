# frozen_string_literal: true

require "json"
require "pathname"
require "mankai/sockets/sql"
require "mankai/sockets/testing/backend_examples"

SPEC_ROOT = Pathname(__dir__)

# database.rb connects and migrates first; the others may use DB.
require SPEC_ROOT.join("support", "database").to_s
Dir[SPEC_ROOT.join("support", "**", "*.rb")].each { |file| require file }
