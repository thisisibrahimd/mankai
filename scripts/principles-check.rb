#!/usr/bin/env ruby
# frozen_string_literal: true

require "optparse"
require_relative "../tools/principles/checker"

root = File.expand_path("..", __dir__)
baseline_path = File.join(root, "tools/principles/principles_baseline.yml")
strict = ENV["PRINCIPLES_STRICT"] == "1"
update_baseline = false

OptionParser.new do |opts|
  opts.banner = "Usage: scripts/principles-check.rb [--strict] [--update-baseline]"
  opts.on("--strict", "Ignore baseline and report all remaining principle violations") { strict = true }
  opts.on("--update-baseline", "Regenerate tools/principles/principles_baseline.yml from current state") do
    update_baseline = true
  end
end.parse!

violations = Mankai::Principles::Checker.new(root).call
baseline = Mankai::Principles::Baseline.new(baseline_path)

if update_baseline
  baseline.write(violations)
  puts "Updated #{baseline_path} with #{violations.size} baselined violations."
  exit 0
end

result = strict ? Mankai::Principles::Baseline::Evaluation.strict(violations) : baseline.evaluate(violations)

if result.ok?
  suffix = result.baselined_count.positive? ? " (#{result.baselined_count} baselined)" : ""
  puts "Principles cross-file check passed#{suffix}."
  exit 0
end

unless result.new_violations.empty?
  heading = strict ? "Open principle violations (#{result.new_violations.size}):" : "New principle violations:"
  warn heading
  result.new_violations.each do |violation|
    warn "  [P#{violation.principle}] #{violation.id}: #{violation.message}"
  end
end

unless result.stale_entries.empty?
  warn "Stale entries in tools/principles/principles_baseline.yml (remove these fixed entries):"
  result.stale_entries.each do |id|
    warn "  - #{id}"
  end
end

exit 1
