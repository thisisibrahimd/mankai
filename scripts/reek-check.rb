#!/usr/bin/env ruby
# frozen_string_literal: true

require "optparse"
require_relative "../tools/quality/reek_checker"

root = File.expand_path("..", __dir__)
baseline_path = File.join(root, "tools/quality/reek_baseline.yml")
strict = ENV["QUALITY_STRICT"] == "1"
update_baseline = false

OptionParser.new do |opts|
  opts.banner = "Usage: scripts/reek-check.rb [--strict] [--update-baseline]"
  opts.on("--strict", "Ignore baseline and report all open Reek warnings") { strict = true }
  opts.on("--update-baseline", "Regenerate tools/quality/reek_baseline.yml from current state") do
    update_baseline = true
  end
end.parse!

warnings = Mankai::Quality::ReekChecker.new(root).call
baseline = Mankai::Quality::ReekBaseline.new(baseline_path)

if update_baseline
  baseline.write(warnings)
  puts "Updated #{baseline_path} with #{warnings.size} baselined warnings."
  exit 0
end

result = if strict
           Mankai::Quality::ReekBaseline::Evaluation.strict(warnings)
         else
           baseline.evaluate(warnings)
         end

if result.ok?
  suffix = result.baselined_count.positive? ? " (#{result.baselined_count} baselined)" : ""
  puts "Reek check passed#{suffix}."
  exit 0
end

unless result.new_warnings.empty?
  heading = strict ? "Open Reek warnings (#{result.new_warnings.size}):" : "New Reek warnings:"
  warn heading
  result.new_warnings.each { |warning| warn "  #{warning.format_summary}" }
end

unless result.stale_entries.empty?
  warn "Stale entries in tools/quality/reek_baseline.yml " \
       "(run `bundle exec ruby scripts/reek-check.rb --update-baseline`):"
  result.stale_entries.each do |entry|
    warn "  - #{entry.id} (expected #{entry.expected_count}, found #{entry.actual_count})"
  end
end

exit 1
