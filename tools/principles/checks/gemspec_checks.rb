# frozen_string_literal: true

require "rubygems"
require "pathname"
require "prism"

module Mankai
  module Principles
    module Checks
      # Cross-file gemspec, dependency, packaging, and Hanami::Diagnostics checks.
      # Enforces PRINCIPLES.md #11, #12, #18, and #20.
      class GemspecChecks
        EXPECTED_AUTHORS = ["Mankai contributors"].freeze
        FORBIDDEN_SERVER_DEPS = %w[puma falcon unicorn iodine thin webrick].freeze
        SERVER_CONSTANTS = /\b(?:Puma|Falcon|Unicorn)\b/
        REQUIRED_METADATA = %w[source_code_uri changelog_uri].freeze
        STDLIB_REQUIRES = %w[
          base64 benchmark cgi date digest erb etc fileutils forwardable io/console
          io/nonblock io/wait ipaddr json logger monitor net/http openssl optparse
          pathname pstore racc rbconfig rdoc securerandom set shellwords singleton
          socket stringio strscan tempfile time timeout tmpdir uri weakref yaml zlib
        ].freeze
        OPTIONAL_GEM_PREFIXES = %w[hanami rspec].freeze

        def initialize(root)
          @root = Pathname(root)
        end

        def call
          violations = []
          gemspec_paths.each do |path|
            spec = load_gemspec(path)
            next unless spec

            gem_dir = path.dirname
            check_spec(spec, gem_dir, violations)
          end
          violations
        end

        private

        def gemspec_paths
          @root.glob("gems/*/*.gemspec").sort
        end

        def load_gemspec(path)
          Dir.chdir(path.dirname) { Gem::Specification.load(path.basename.to_s) }
        end

        def check_spec(spec, gem_dir, violations)
          check_runtime_deps(spec, violations)
          check_server_coupling(spec.name, gem_dir, violations)
          check_packaged_files(spec, violations)
          check_declared_requires(spec, gem_dir, violations)
          check_sql_core_pin(spec, violations)
          check_metadata(spec, violations)
          check_diagnostics_wiring(spec, gem_dir, violations)
        end

        def check_runtime_deps(spec, violations)
          spec.runtime_dependencies.each do |dep|
            if dep.name.start_with?("hanami")
              violations << Violation.new(
                id: "gemspec_no_hanami_dep:#{spec.name}:#{dep.name}",
                principle: 12,
                message: "#{spec.name}.gemspec must not depend on #{dep.name} at runtime (PRINCIPLES.md #12)"
              )
            elsif FORBIDDEN_SERVER_DEPS.include?(dep.name)
              violations << Violation.new(
                id: "gemspec_no_server_dep:#{spec.name}:#{dep.name}",
                principle: 11,
                message: "#{spec.name}.gemspec must not depend on server gem #{dep.name} (PRINCIPLES.md #11)"
              )
            end
          end
        end

        def check_server_coupling(gem_name, gem_dir, violations)
          gem_dir.glob("lib/**/*.rb").sort.each do |file|
            code = strip_comments(file.read)
            next unless code.match?(SERVER_CONSTANTS)

            rel = file.relative_path_from(@root).to_s
            violations << Violation.new(
              id: "no_server_coupling:#{rel}",
              principle: 11,
              message: "#{rel} references a specific Rack server (Puma/Falcon/Unicorn) (PRINCIPLES.md #11)"
            )
          end
        end

        def check_packaged_files(spec, violations)
          bad = spec.files.select { |f| f.start_with?("spec/", "js/test/") || f == "package.json" }
          return if bad.empty?

          violations << Violation.new(
            id: "gemspec_clean_files:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec packages test/dev files: #{bad.sort.join(", ")} (PRINCIPLES.md #18)"
          )
        end

        def check_declared_requires(spec, gem_dir, violations)
          declared = spec.runtime_dependencies.map(&:name)
          unconditional_requires(gem_dir).each do |req, rel|
            next if allowed_require?(req, spec.name, declared)

            violations << Violation.new(
              id: "gemspec_declared_require:#{spec.name}:#{req}",
              principle: 18,
              message: "#{rel} unconditionally requires `#{req}`, which is missing from " \
                       "#{spec.name}.gemspec runtime dependencies (PRINCIPLES.md #18)"
            )
          end
        end

        def unconditional_requires(gem_dir)
          found = {}
          gem_dir.glob("lib/**/*.rb").sort.each do |file|
            rel = file.relative_path_from(@root).to_s
            result = Prism.parse(file.read)
            collect_unconditional_requires(result.value, rel, found)
          end
          found
        end

        def collect_unconditional_requires(node, rel, found)
          return unless node
          return if node.is_a?(Prism::BeginNode) && rescues_load_error?(node)

          record_require_call(node, rel, found) if node.is_a?(Prism::CallNode)
          node.compact_child_nodes.each { |child| collect_unconditional_requires(child, rel, found) }
        end

        def record_require_call(node, rel, found)
          return unless node.receiver.nil? && node.name == :require

          arg = node.arguments&.arguments&.first
          return unless arg.is_a?(Prism::StringNode)

          found[arg.unescaped] ||= rel
        end

        def rescues_load_error?(begin_node)
          rescue_clause = begin_node.rescue_clause
          while rescue_clause
            exceptions = rescue_clause.exceptions
            return true if exceptions.any? { |e| e.slice.end_with?("LoadError") }

            rescue_clause = rescue_clause.subsequent
          end
          false
        end

        def allowed_require?(req, gem_name, declared)
          stdlib_or_self_require?(req, gem_name) || optional_subpath?(req) || declared_dep?(req, declared)
        end

        def stdlib_or_self_require?(req, gem_name)
          top = req.split("/").first
          STDLIB_REQUIRES.include?(req) || STDLIB_REQUIRES.include?(top) ||
            (req.start_with?("mankai/") && req.tr("/", "-").start_with?(gem_name))
        end

        def optional_subpath?(req)
          top = req.split("/").first
          OPTIONAL_GEM_PREFIXES.include?(top) && req != top
        end

        def declared_dep?(req, declared)
          top = req.split("/").first
          declared.any? do |dep|
            dep_path = dep.tr("-", "/")
            [dep, dep_path].include?(req) || [dep, dep_path].include?(top)
          end
        end

        def check_sql_core_pin(spec, violations)
          return unless spec.name.end_with?("-sql")

          core_name = spec.name.delete_suffix("-sql")
          dep = spec.runtime_dependencies.find { |d| d.name == core_name }
          reqs = dep ? dep.requirement.as_list : []
          return if reqs.any? { |r| r.match?(/\A~>\s*\d+\.\d+\.0\z/) }

          violations << Violation.new(
            id: "gemspec_sql_pins_core:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec should pin `#{core_name}` with `~> x.y.0` (found: #{reqs.inspect}) " \
                     "(PRINCIPLES.md #18)"
          )
        end

        def check_metadata(spec, violations)
          check_authors(spec, violations)
          check_ruby_version(spec, violations)
          check_mfa(spec, violations)
          check_metadata_uris(spec, violations)
        end

        def check_authors(spec, violations)
          return if spec.authors == EXPECTED_AUTHORS

          violations << Violation.new(
            id: "gemspec_authors:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec authors should be #{EXPECTED_AUTHORS.inspect} " \
                     "(found #{spec.authors.inspect}) (PRINCIPLES.md #18)"
          )
        end

        def check_ruby_version(spec, violations)
          req = spec.required_ruby_version
          return if req && !req.satisfied_by?(Gem::Version.new("3.2.9")) && req.satisfied_by?(Gem::Version.new("3.3.0"))

          violations << Violation.new(
            id: "gemspec_ruby_version:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec must require Ruby >= 3.3 (PRINCIPLES.md #18)"
          )
        end

        def check_mfa(spec, violations)
          return if spec.metadata["rubygems_mfa_required"] == "true"

          violations << Violation.new(
            id: "gemspec_mfa:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec must set metadata['rubygems_mfa_required'] = 'true' (PRINCIPLES.md #18)"
          )
        end

        def check_metadata_uris(spec, violations)
          missing = REQUIRED_METADATA.reject { |key| spec.metadata[key] && !spec.metadata[key].empty? }
          missing.unshift("homepage") if spec.homepage.nil? || spec.homepage.empty?
          return if missing.empty?

          violations << Violation.new(
            id: "gemspec_metadata_uris:#{spec.name}",
            principle: 18,
            message: "#{spec.name}.gemspec missing metadata keys: #{missing.join(", ")} (PRINCIPLES.md #18)"
          )
        end

        def check_diagnostics_wiring(spec, gem_dir, violations)
          return unless spec.name.end_with?("-sql")

          diag_rel = spec.metadata["hanami_diagnostics"]
          unless diag_rel && !diag_rel.empty?
            violations << Violation.new(
              id: "hanami_diagnostics_metadata:#{spec.name}",
              principle: 20,
              message: "#{spec.name}.gemspec must declare metadata['hanami_diagnostics'] (PRINCIPLES.md #20)"
            )
            return
          end

          check_diagnostics_files(spec.name, gem_dir, diag_rel, violations)
        end

        def check_diagnostics_files(gem_name, gem_dir, diag_rel, violations)
          unless (gem_dir / diag_rel).exist?
            violations << Violation.new(
              id: "hanami_diagnostics_file:#{gem_name}",
              principle: 20,
              message: "#{gem_name} declares hanami_diagnostics `#{diag_rel}` but file is missing (PRINCIPLES.md #20)"
            )
          end

          entry = gem_dir / "lib/#{gem_name.tr("-", "/")}.rb"
          if entry.exist? && !entry.read.include?("hanami_diagnostics")
            violations << Violation.new(
              id: "hanami_diagnostics_zeitwerk_ignore:#{gem_name}",
              principle: 20,
              message: "#{gem_name} must ignore hanami_diagnostics.rb in gem_loader (PRINCIPLES.md #20)"
            )
          end

          return if gem_dir.glob("spec/unit/**/*diagnostics*_spec.rb").any?

          violations << Violation.new(
            id: "hanami_diagnostics_spec:#{gem_name}",
            principle: 20,
            message: "#{gem_name} is missing a unit spec for its Hanami diagnostics (PRINCIPLES.md #20)"
          )
        end

        def strip_comments(source)
          source.lines.reject { |line| line.lstrip.start_with?("#") }.join
        end
      end
    end
  end
end
