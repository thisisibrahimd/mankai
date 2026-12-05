# frozen_string_literal: true

require "json"
require "pathname"
require "mankai/sockets"
require "mankai/sockets/testing"
require "mankai/sockets/testing/backend_examples"

SPEC_ROOT = Pathname(__dir__)

Dir[SPEC_ROOT.join("support", "**", "*.rb")].each { |file| require file }
