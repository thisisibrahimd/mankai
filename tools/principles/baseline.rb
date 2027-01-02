# frozen_string_literal: true

require "yaml"
require "pathname"

module Mankai
  module Principles
    # Ratchet-down baseline evaluator for cross-file principle checks.
    #
    # - Fails on any new violation not listed in the baseline.
    # - Fails on any stale baseline entry that no longer fires (so fixed items
    #   are pruned immediately and cannot regress silently).
    # - Supports `strict: true` to ignore the baseline and list every open gap.
    class Baseline
      Evaluation = Data.define(:new_violations, :stale_entries, :baselined_count) do
        def ok?
          new_violations.empty? && stale_entries.empty?
        end
      end

      def initialize(path)
        @path = Pathname(path)
      end

      def entries
        return {} unless @path.exist?

        loaded = YAML.safe_load_file(@path)
        loaded.is_a?(Hash) ? loaded : {}
      end

      def evaluate(violations, strict: false)
        return Evaluation.new(new_violations: violations, stale_entries: [], baselined_count: 0) if strict

        known = entries
        current_ids = violations.map(&:id)
        new_violations = violations.reject { |v| known.key?(v.id) }
        stale_entries = known.keys.reject { |id| current_ids.include?(id) }.sort
        baselined_count = violations.size - new_violations.size

        Evaluation.new(
          new_violations: new_violations,
          stale_entries: stale_entries,
          baselined_count: baselined_count
        )
      end

      def write!(violations)
        map = violations.sort_by(&:id).each_with_object({}) { |v, h| h[v.id] = v.message }
        header = <<~YAML
          # Pre-existing cross-file principle violations to burn down in follow-up alignment PRs.
          # CI fails on any new violation AND on any stale entry that has already been fixed.

        YAML
        body = map.empty? ? "{}\n" : YAML.dump(map, line_width: -1).delete_prefix("---\n")
        @path.write("#{header}#{body}")
      end
    end
  end
end
