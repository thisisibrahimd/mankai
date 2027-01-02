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
    # - Supports strict evaluation that ignores the baseline and lists every open gap.
    class Baseline
      # Result of comparing current principle violations against the stored baseline.
      Evaluation = Data.define(:new_violations, :stale_entries, :baselined_count) do
        def self.strict(violations)
          new(new_violations: violations, stale_entries: [], baselined_count: 0)
        end

        def self.compare(violations, known)
          current_ids = violations.map(&:id)
          new_violations = violations.reject { |violation| known.key?(violation.id) }
          stale_entries = known.keys.reject { |id| current_ids.include?(id) }.sort

          new(
            new_violations: new_violations,
            stale_entries: stale_entries,
            baselined_count: violations.size - new_violations.size
          )
        end

        def ok?
          new_violations.empty? && stale_entries.empty?
        end
      end

      HEADER = <<~YAML
        # Pre-existing cross-file principle violations to burn down in follow-up alignment PRs.
        # CI fails on any new violation AND on any stale entry that has already been fixed.

      YAML

      def initialize(path)
        @path = Pathname(path)
      end

      def entries
        return {} unless @path.exist?

        loaded = YAML.safe_load_file(@path)
        loaded.is_a?(Hash) ? loaded : {}
      end

      def evaluate(violations)
        Evaluation.compare(violations, entries)
      end

      def write(violations)
        @path.write("#{HEADER}#{Baseline.format_violations(violations)}")
      end

      def self.format_violations(violations)
        map = violations.sort_by(&:id).to_h { |violation| [violation.id, violation.message] }
        map.empty? ? "{}\n" : YAML.dump(map, line_width: -1).delete_prefix("---\n")
      end
    end
  end
end
