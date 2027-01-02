# frozen_string_literal: true

require "json"
require "pathname"
require "mankai/workflows"

SPEC_ROOT = Pathname(__dir__)

Dir[SPEC_ROOT.join("support", "**", "*.rb")].sort.each { |file| require file }
