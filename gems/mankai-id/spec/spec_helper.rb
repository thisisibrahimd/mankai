# frozen_string_literal: true

require "pathname"
require "mankai/id"

SPEC_ROOT = Pathname(__dir__)

Dir[SPEC_ROOT.join("support", "**", "*.rb")].each { |file| require file }
