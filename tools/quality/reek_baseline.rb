# frozen_string_literal: true

require "json"
require "pathname"
require "yaml"

module Mankai
  # Deterministic code-quality checks (rubocop-performance, rubocop-rspec, Reek).
  module Quality
    # Ratchet-down baseline evaluator for Reek smell warnings.
    #
    # - Fails on any new warning or increased count for an existing warning ID.
    # - Fails on any stale baseline entry whose count has decreased or disappeared,
    #   so burned-down smells are locked in immediately.
    # - Supports strict evaluation that ignores the baseline entirely.
    class ReekBaseline
      # Result of comparing current Reek warnings against the stored baseline.
      Evaluation = Data.define(:new_warnings, :stale_entries, :baselined_count) do
        def self.strict(warnings)
          new(new_warnings: warnings, stale_entries: [], baselined_count: 0)
        end

        def self.compare(warnings, known)
          grouped = warnings.group_by(&:id)
          new_warnings = ReekBaseline.new_warnings_for(grouped, known)
          stale_entries = ReekBaseline.stale_entries_for(grouped, known)
          new(
            new_warnings: new_warnings,
            stale_entries: stale_entries,
            baselined_count: warnings.size - new_warnings.size
          )
        end

        def ok?
          new_warnings.empty? && stale_entries.empty?
        end
      end

      # One baseline entry whose expected count exceeds the current warning count.
      StaleEntry = Data.define(:id, :expected_count, :actual_count)

      HEADER = <<~YAML
        # Pre-existing Reek smell warnings to burn down in follow-up PRs.
        # CI fails on any new warning AND on any stale entry that has been fixed.
        # Regenerate after burning down smells with:
        #   bundle exec ruby scripts/reek-check.rb --update-baseline

      YAML

      def initialize(path)
        @path = Pathname(path)
      end

      def entries
        return {} unless @path.exist?

        loaded = YAML.safe_load_file(@path)
        loaded.is_a?(Hash) ? loaded : {}
      end

      def evaluate(warnings)
        Evaluation.compare(warnings, entries)
      end

      def write(warnings)
        @path.write("#{HEADER}#{ReekBaseline.format_counts(warnings)}")
      end

      def self.format_counts(warnings)
        counts = warnings.map(&:id).tally.sort
        return "{}\n" if counts.empty?

        counts.map { |id, count| "#{JSON.generate(id)}: #{count}\n" }.join
      end

      def self.new_warnings_for(grouped, known)
        grouped.flat_map do |id, items|
          allowed = known.fetch(id, 0)
          items.drop(allowed)
        end
      end

      def self.stale_entries_for(grouped, known)
        known.sort.filter_map do |id, expected|
          actual = grouped.fetch(id, []).size
          StaleEntry.new(id: id, expected_count: expected, actual_count: actual) if actual < expected
        end
      end
    end
  end
end
