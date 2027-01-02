# frozen_string_literal: true

require "pathname"
require "reek"
require "reek/cli/options"
require "reek/source/source_locator"
require_relative "reek_baseline"

module Mankai
  module Quality
    # Normalized Reek smell warning with a line-independent baseline identifier.
    Warning = Data.define(:id, :source, :context, :smell_type, :message, :lines) do
      def self.from_smell(smell)
        source = smell.source.to_s
        context = smell.context.to_s
        smell_type = smell.smell_type.to_s
        message = smell.message.to_s
        new(
          id: "#{source}:#{context}:#{smell_type}:#{message}",
          source: source,
          context: context,
          smell_type: smell_type,
          message: message,
          lines: smell.lines.dup.freeze
        )
      end

      def format_summary
        line_list = lines.join(", ")
        "#{source}:#{line_list} [#{smell_type}] #{context} #{message}"
      end
    end

    # Runs Reek across the configured repository paths using .reek.yml.
    class ReekChecker
      DEFAULT_PATHS = %w[gems examples/demo_app tools scripts].freeze

      def initialize(root, config_path: nil, paths: DEFAULT_PATHS)
        @root = Pathname(root)
        @config_path = config_path ? Pathname(config_path) : @root / ".reek.yml"
        @paths = paths
      end

      def call
        Dir.chdir(@root) do
          config = load_configuration
          scan_sources(config).flat_map { |source| self.class.examine_source(source, config) }
            .sort_by { |warning| [warning.id, warning.lines] }
        end
      end

      def self.examine_source(source, config)
        Reek::Examiner.new(source, configuration: config).smells.map do |smell|
          Warning.from_smell(smell)
        end
      end

      private

      def load_configuration
        return Reek::Configuration::AppConfiguration.default unless @config_path.exist?

        Reek::Configuration::AppConfiguration.from_path(@config_path)
      end

      def scan_sources(config)
        existing = @paths.select { |path| Pathname(path).exist? }
        return [] if existing.empty?

        Reek::Source::SourceLocator.new(existing, configuration: config).sources
      end
    end
  end
end
