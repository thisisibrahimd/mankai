# frozen_string_literal: true

require "pathname"
require "mankai/jobs"

SPEC_ROOT = Pathname(__dir__)

Dir[SPEC_ROOT.join("support", "**", "*.rb")].each { |file| require file }
