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
        CORE_PLUGGABLE_GEMS = %w[mankai-cache mankai-jobs mankai-sockets].freeze
        RUBOCOP_PACKAGES = %w[
          gems/mankai-id gems/mankai-jobs gems/mankai-jobs-sql gems/mankai-cache
          gems/mankai-cache-sql gems/mankai-sockets gems/mankai-sockets-sql examples/demo_app
        ].freeze

        EVENT_FILES = {
          "mankai-cache" => ["lib/mankai/cache/instrumenter.rb", "mankai.cache"],
          "mankai-jobs" => ["lib/mankai/jobs/instrumenter.rb", "mankai.jobs"],
          "mankai-jobs-sql" => ["lib/mankai/jobs/sql/database.rb", "mankai.jobs.sql"],
          "mankai-sockets" => ["lib/mankai/sockets/instrumenter.rb", "mankai.sockets"]
        }.freeze

        def initialize(root)
          @root = Pathname(root)
        end

        def call
          violations = []
          check_readme_env_in_providers(violations)
          check_sockets_readme_standalone(violations)
          check_readme_events_parity(violations)
          check_js_esm_hygiene(violations)
          check_rubocop_sync(violations)
          check_changie_dates(violations)
          check_loading_specs(violations)
          check_shared_examples(violations)
          check_cache_default_serializer(violations)
          violations
        end

        private

        def check_readme_env_in_providers(violations)
          readme_paths = [@root / "README.md", *@root.glob("gems/*/README.md").sort]
          readme_paths.select(&:exist?).each do |path|
            next unless provider_block_uses_env?(path.read)

            rel = path.relative_path_from(@root).to_s
            violations << Violation.new(
              id: "readme_no_env_in_provider:#{rel}",
              principle: 8,
              message: "#{rel} uses `ENV` inside a provider snippet; show `target[\"settings\"]` instead " \
                       "(PRINCIPLES.md #8)"
            )
          end
        end

        def provider_block_uses_env?(markdown)
          markdown.scan(/^[ \t]*```ruby\n(.*?)^[ \t]*```/m).any? do |(block)|
            provider_snippet = block.match?(/(?:register|configure)_provider|\bconfig\.\w+\s*=/)
            provider_snippet && block.match?(/\bENV(?:\[|\.fetch)/)
          end
        end

        def check_sockets_readme_standalone(violations)
          readme = @root / "gems/mankai-sockets/README.md"
          return unless readme.exist?

          req_section = readme.read[/^## Requirements\s*\n(.*?)(?=^## |\z)/m, 1].to_s
          hanami_line = req_section.lines.find { |line| line.match?(/^\s*-\s*Hanami\b/i) }
          return unless hanami_line && !hanami_line.match?(/optional/i)

          violations << Violation.new(
            id: "readme_standalone_sockets:gems/mankai-sockets/README.md",
            principle: 12,
            message: "gems/mankai-sockets/README.md lists Hanami as a hard requirement under Requirements " \
                     "(PRINCIPLES.md #12)"
          )
        end

        def check_readme_events_parity(violations)
          EVENT_FILES.each do |gem_name, (rel_src, prefix)|
            src = @root / "gems/#{gem_name}/#{rel_src}"
            readme = @root / "gems/#{gem_name}/README.md"
            next unless src.exist? && readme.exist?

            doc = readme.read
            extract_events(src.read).each do |event|
              full_name = "#{prefix}.#{event}"
              next if doc.include?(full_name)

              violations << Violation.new(
                id: "readme_event_documented:#{gem_name}:#{full_name}",
                principle: 13,
                message: "#{gem_name}/README.md does not document instrumented event `#{full_name}` " \
                         "(PRINCIPLES.md #13)"
              )
            end
          end
        end

        def extract_events(source)
          match = source.match(/EVENTS\s*=\s*%[iw]\[([^\]]+)\]/m)
          return [] unless match

          match[1].split
        end

        def check_js_esm_hygiene(violations)
          js_path = @root / "gems/mankai-sockets/js/mankai-sockets.js"
          return unless js_path.exist?

          content = js_path.read
          unless content.match?(/^\s*export\b/)
            violations << Violation.new(
              id: "js_esm_exports:gems/mankai-sockets/js/mankai-sockets.js",
              principle: 14,
              message: "gems/mankai-sockets/js/mankai-sockets.js must use ES module exports (PRINCIPLES.md #14)"
            )
          end

          return unless content.match?(/\b(?:window|globalThis)\.[A-Za-z_$][\w$]*\s*=/)

          violations << Violation.new(
            id: "js_no_globals:gems/mankai-sockets/js/mankai-sockets.js",
            principle: 14,
            message: "gems/mankai-sockets/js/mankai-sockets.js must not assign to window/globalThis " \
                     "(PRINCIPLES.md #14)"
          )
        end

        def check_rubocop_sync(violations)
          hashes = RUBOCOP_PACKAGES.each_with_object({}) do |pkg, map|
            file = @root / pkg / ".rubocop.yml"
            map[pkg] = file.exist? ? Digest::SHA256.file(file).hexdigest : nil
          end

          present = hashes.compact
          return if present.empty?

          baseline_hash = present.values.tally.max_by { |_, count| count }.first
          hashes.each do |pkg, digest|
            next if digest == baseline_hash

            violations << Violation.new(
              id: "rubocop_config_sync:#{pkg}",
              principle: 15,
              message: "#{pkg}/.rubocop.yml differs from the synced Hanakai config (run `make lint/config`) " \
                       "(PRINCIPLES.md #15)"
            )
          end
        end

        def check_changie_dates(violations)
          @root.glob("gems/*/.changie.yaml").sort.each do |path|
            next if path.read.match?(/versionFormat:.*2006-01-02/)

            rel = path.relative_path_from(@root).to_s
            violations << Violation.new(
              id: "changie_release_date:#{rel}",
              principle: 15,
              message: "#{rel} versionFormat must include a release date (`2006-01-02`) (PRINCIPLES.md #15)"
            )
          end
        end

        def check_loading_specs(violations)
          @root.glob("gems/*").select(&:directory?).sort.each do |gem_dir|
            next if (gem_dir / "spec/integration/loading_spec.rb").exist?

            violations << Violation.new(
              id: "loading_spec_present:#{gem_dir.basename}",
              principle: 16,
              message: "gems/#{gem_dir.basename} is missing spec/integration/loading_spec.rb (PRINCIPLES.md #16)"
            )
          end
        end

        def check_shared_examples(violations)
          CORE_PLUGGABLE_GEMS.each do |gem_name|
            gem_dir = @root / "gems" / gem_name
            next unless gem_dir.directory?
            next if gem_dir.glob("lib/**/testing/*_examples.rb").any?

            violations << Violation.new(
              id: "shared_examples_present:#{gem_name}",
              principle: 16,
              message: "gems/#{gem_name} must ship reusable contract shared examples under " \
                       "lib/**/testing/*_examples.rb (PRINCIPLES.md #16)"
            )
          end
        end

        def check_cache_default_serializer(violations)
          checks = {
            "gems/mankai-cache/lib/mankai/cache/coder.rb" => /def initialize\([^)]*serializer:\s*:json\b/m,
            "gems/mankai-cache/lib/mankai/cache/provider_source.rb" => /setting\s+:serializer,\s*default:\s*:json\b/
          }

          checks.each do |rel, pattern|
            path = @root / rel
            next unless path.exist?
            next if path.read.match?(pattern)

            violations << Violation.new(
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
