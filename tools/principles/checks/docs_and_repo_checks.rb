# frozen_string_literal: true

require "digest"
require "pathname"

module Mankai
  module Principles
    module Checks
      # Cross-file documentation, repo-sync, JS hygiene, testing contract, and
      # default-serializer checks. Enforces PRINCIPLES.md #8, #12, #13, #14,
      # #15, #16, and #17.
      class DocsAndRepoChecks
        CORE_PLUGGABLE_GEMS = %w[mankai-cache mankai-jobs mankai-sockets mankai-workflows].freeze
        RUBOCOP_PACKAGES = %w[
          gems/mankai-id gems/mankai-jobs gems/mankai-jobs-sql gems/mankai-cache
          gems/mankai-cache-sql gems/mankai-sockets gems/mankai-sockets-sql
          gems/mankai-workflows gems/mankai-workflows-sql examples/demo_app
        ].freeze

        EVENT_FILES = {
          "mankai-cache" => ["lib/mankai/cache/instrumenter.rb", "mankai.cache"],
          "mankai-jobs" => ["lib/mankai/jobs/instrumenter.rb", "mankai.jobs"],
          "mankai-jobs-sql" => ["lib/mankai/jobs/sql/database.rb", "mankai.jobs.sql"],
          "mankai-sockets" => ["lib/mankai/sockets/instrumenter.rb", "mankai.sockets"],
          "mankai-workflows" => ["lib/mankai/workflows/instrumenter.rb", "mankai.workflows"]
        }.freeze

        def initialize(root)
          @root = Pathname(root)
          @violations = []
        end

        def call
          @violations = []
          check_readme_env_in_providers
          check_sockets_readme_standalone
          check_readme_events_parity
          check_js_esm_hygiene
          check_rubocop_sync
          check_changie_dates
          check_loading_specs
          check_shared_examples
          check_cache_default_serializer
          @violations
        end

        def self.provider_block_uses_env?(markdown)
          markdown.scan(/^[ \t]*```ruby\n(.*?)^[ \t]*```/m).any? do |(block)|
            provider_snippet = block.match?(/(?:register|configure)_provider|\bconfig\.\w+\s*=/)
            provider_snippet && block.match?(/\bENV(?:\[|\.fetch)/)
          end
        end

        def self.extract_events(source)
          match = source.match(/EVENTS\s*=\s*%[iw]\[([^\]]+)\]/m)
          return [] unless match

          match[1].split
        end

        def self.majority_digest(present)
          return nil if present.empty?

          present.tally.max_by { |_, count| count }.first
        end

        private

        def record_violation(id:, principle:, message:)
          @violations << Violation.new(id: id, principle: principle, message: message)
        end

        def read_file(rel)
          full_path = (@root / rel).to_s
          File.read(full_path) if File.exist?(full_path)
        end

        def check_readme_env_in_providers
          readme_paths = [@root / "README.md", *@root.glob("gems/*/README.md").sort]
          readme_paths.select(&:exist?).each do |path|
            next unless self.class.provider_block_uses_env?(path.read)

            rel = path.relative_path_from(@root).to_s
            record_violation(
              id: "readme_no_env_in_provider:#{rel}",
              principle: 8,
              message: "#{rel} uses `ENV` inside a provider snippet; show `target[\"settings\"]` instead " \
                       "(PRINCIPLES.md #8)"
            )
          end
        end

        def check_sockets_readme_standalone
          readme = read_file("gems/mankai-sockets/README.md")
          return unless readme

          req_section = readme[/^## Requirements\s*\n(.*?)(?=^## |\z)/m, 1].to_s
          hanami_line = req_section.lines.find { |line| line.match?(/^\s*-\s*Hanami\b/i) }
          return unless hanami_line && !hanami_line.match?(/optional/i)

          record_violation(
            id: "readme_standalone_sockets:gems/mankai-sockets/README.md",
            principle: 12,
            message: "gems/mankai-sockets/README.md lists Hanami as a hard requirement under Requirements " \
                     "(PRINCIPLES.md #12)"
          )
        end

        def check_readme_events_parity
          EVENT_FILES.each do |gem_name, (rel_src, prefix)|
            check_gem_events_documented(gem_name, rel_src, prefix)
          end
        end

        def check_gem_events_documented(gem_name, rel_src, prefix)
          source = read_file("gems/#{gem_name}/#{rel_src}")
          doc = read_file("gems/#{gem_name}/README.md")
          return unless source && doc

          self.class.extract_events(source).each do |event|
            full_name = "#{prefix}.#{event}"
            next if doc.include?(full_name)

            record_violation(
              id: "readme_event_documented:#{gem_name}:#{full_name}",
              principle: 13,
              message: "#{gem_name}/README.md does not document instrumented event `#{full_name}` " \
                       "(PRINCIPLES.md #13)"
            )
          end
        end

        def check_js_esm_hygiene
          js_source = read_file("gems/mankai-sockets/js/mankai-sockets.js")
          return unless js_source

          unless js_source.match?(/^\s*export\b/)
            record_violation(
              id: "js_esm_exports:gems/mankai-sockets/js/mankai-sockets.js",
              principle: 14,
              message: "gems/mankai-sockets/js/mankai-sockets.js must use ES module exports (PRINCIPLES.md #14)"
            )
          end

          return unless js_source.match?(/\b(?:window|globalThis)\.[A-Za-z_$][\w$]*\s*=/)

          record_violation(
            id: "js_no_globals:gems/mankai-sockets/js/mankai-sockets.js",
            principle: 14,
            message: "gems/mankai-sockets/js/mankai-sockets.js must not assign to window/globalThis " \
                     "(PRINCIPLES.md #14)"
          )
        end

        def check_rubocop_sync
          digests = RUBOCOP_PACKAGES.to_h do |pkg|
            file = @root / pkg / ".rubocop.yml"
            [pkg, file.exist? ? Digest::SHA256.file(file).hexdigest : nil]
          end
          baseline_hash = self.class.majority_digest(digests.values.compact)
          return unless baseline_hash

          digests.each do |pkg, digest|
            next if digest == baseline_hash

            record_violation(
              id: "rubocop_config_sync:#{pkg}",
              principle: 15,
              message: "#{pkg}/.rubocop.yml differs from the synced Hanakai config (run `make lint/config`) " \
                       "(PRINCIPLES.md #15)"
            )
          end
        end

        def check_changie_dates
          @root.glob("gems/*/.changie.yaml").sort.each do |path|
            next if path.read.match?(/versionFormat:.*2006-01-02/)

            rel = path.relative_path_from(@root).to_s
            record_violation(
              id: "changie_release_date:#{rel}",
              principle: 15,
              message: "#{rel} versionFormat must include a release date (`2006-01-02`) (PRINCIPLES.md #15)"
            )
          end
        end

        def check_loading_specs
          @root.glob("gems/*").select(&:directory?).sort.each do |gem_dir|
            gem_name = gem_dir.basename.to_s
            next if (@root / "gems" / gem_name / "spec/integration/loading_spec.rb").exist?

            record_violation(
              id: "loading_spec_present:#{gem_name}",
              principle: 16,
              message: "gems/#{gem_name} is missing spec/integration/loading_spec.rb (PRINCIPLES.md #16)"
            )
          end
        end

        def check_shared_examples
          CORE_PLUGGABLE_GEMS.each do |gem_name|
            gem_dir = @root / "gems" / gem_name
            next unless gem_dir.directory?
            next if @root.glob("gems/#{gem_name}/lib/**/testing/*_examples.rb").any?

            record_violation(
              id: "shared_examples_present:#{gem_name}",
              principle: 16,
              message: "gems/#{gem_name} must ship reusable contract shared examples under " \
                       "lib/**/testing/*_examples.rb (PRINCIPLES.md #16)"
            )
          end
        end

        def check_cache_default_serializer
          checks = {
            "gems/mankai-cache/lib/mankai/cache/coder.rb" => /def initialize\([^)]*serializer:\s*:json\b/m,
            "gems/mankai-cache/lib/mankai/cache/provider_source.rb" => /setting\s+:serializer,\s*default:\s*:json\b/
          }

          checks.each do |rel, pattern|
            source = read_file(rel)
            next unless source
            next if source.match?(pattern)

            record_violation(
              id: "cache_default_serializer_json:#{rel}",
              principle: 17,
              message: "#{rel} must default serializer to `:json` instead of `:marshal` (PRINCIPLES.md #17)"
            )
          end
        end
      end
    end
  end
end
