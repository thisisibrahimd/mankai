# frozen_string_literal: true

require "pathname"
require "mankai/cache"
require "mankai/cache/testing/store_examples"

SPEC_ROOT = Pathname(__dir__)

Dir[SPEC_ROOT.join("support", "**", "*.rb")].each { |file| require file }
