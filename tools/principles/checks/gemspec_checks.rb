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
        def initialize(root)
          @root = Pathname(root)
        end

        def call
          @root.glob("gems/*/*.gemspec").sort.flat_map do |path|
            spec = self.class.load_gemspec(path)
            spec ? GemAudit.new(root: @root, gem_dir: path.dirname, spec: spec).call : []
          end
        end

        def self.load_gemspec(path)
          Dir.chdir(path.dirname) { Gem::Specification.load(path.basename.to_s) }
        end

        # Audits one gem's gemspec, packaging, server coupling, and diagnostics wiring.
        class GemAudit
          EXPECTED_AUTHORS = ["Mankai contributors"].freeze
          FORBIDDEN_SERVER_DEPS = %w[puma falcon unicorn iodine thin webrick].freeze
          SERVER_CONSTANTS = /\b(?:Puma|Falcon|Unicorn)\b/
          REQUIRED_METADATA = %w[source_code_uri changelog_uri].freeze

          def initialize(root:, gem_dir:, spec:)
            @root = root
            @gem_dir = gem_dir
            @spec = spec
            @gem_name = spec.name
            @violations = []
          end

          def call
            check_runtime_deps
            check_server_coupling
            check_packaged_files
            check_declared_requires
            check_sql_core_pin
            check_metadata
            check_diagnostics_wiring
            @violations
          end

          def self.strip_comments(source)
            source.lines.reject { |line| line.lstrip.start_with?("#") }.join
          end

          private

          def record(id:, principle:, message:)
            @violations << Violation.new(id: id, principle: principle, message: message)
          end

          def check_runtime_deps
            @spec.runtime_dependencies.each do |dep|
              dep_name = dep.name
              if dep_name.start_with?("hanami")
                record(
                  id: "gemspec_no_hanami_dep:#{@gem_name}:#{dep_name}",
                  principle: 12,
                  message: "#{@gem_name}.gemspec must not depend on #{dep_name} at runtime (PRINCIPLES.md #12)"
                )
              elsif FORBIDDEN_SERVER_DEPS.include?(dep_name)
                record(
                  id: "gemspec_no_server_dep:#{@gem_name}:#{dep_name}",
                  principle: 11,
                  message: "#{@gem_name}.gemspec must not depend on server gem #{dep_name} (PRINCIPLES.md #11)"
                )
              end
            end
          end

          def check_server_coupling
            @gem_dir.glob("lib/**/*.rb").sort.each do |file|
              next unless self.class.strip_comments(file.read).match?(SERVER_CONSTANTS)

              rel = file.relative_path_from(@root).to_s
              record(
                id: "no_server_coupling:#{rel}",
                principle: 11,
                message: "#{rel} references a specific Rack server (Puma/Falcon/Unicorn) (PRINCIPLES.md #11)"
              )
            end
          end

          def check_packaged_files
            bad = @spec.files.select { |file| file.start_with?("spec/", "js/test/") || file == "package.json" }
            return if bad.empty?

            record(
              id: "gemspec_clean_files:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec packages test/dev files: #{bad.sort.join(", ")} (PRINCIPLES.md #18)"
            )
          end

          def check_declared_requires
            scanner = RequireScanner.new(root: @root, gem_dir: @gem_dir, spec: @spec)
            scanner.undeclared_requires.each do |req, rel|
              record(
                id: "gemspec_declared_require:#{@gem_name}:#{req}",
                principle: 18,
                message: "#{rel} unconditionally requires `#{req}`, which is missing from " \
                         "#{@gem_name}.gemspec runtime dependencies (PRINCIPLES.md #18)"
              )
            end
          end

          def check_sql_core_pin
            return unless @gem_name.end_with?("-sql")

            core_name = @gem_name.delete_suffix("-sql")
            dep = @spec.runtime_dependencies.find { |item| item.name == core_name }
            reqs = dep ? dep.requirement.as_list : []
            return if reqs.any? { |req| req.match?(/\A~>\s*\d+\.\d+\.0\z/) }

            record(
              id: "gemspec_sql_pins_core:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec should pin `#{core_name}` with `~> x.y.0` (found: #{reqs.inspect}) " \
                       "(PRINCIPLES.md #18)"
            )
          end

          def check_metadata
            check_authors
            check_ruby_version
            check_mfa
            check_metadata_uris
          end

          def check_authors
            return if @spec.authors == EXPECTED_AUTHORS

            record(
              id: "gemspec_authors:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec authors should be #{EXPECTED_AUTHORS.inspect} " \
                       "(found #{@spec.authors.inspect}) (PRINCIPLES.md #18)"
            )
          end

          def check_ruby_version
            req = @spec.required_ruby_version
            return if req && !req.satisfied_by?(Gem::Version.new("3.2.9")) && req.satisfied_by?(Gem::Version.new("3.3.0"))

            record(
              id: "gemspec_ruby_version:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec must require Ruby >= 3.3 (PRINCIPLES.md #18)"
            )
          end

          def check_mfa
            return if @spec.metadata["rubygems_mfa_required"] == "true"

            record(
              id: "gemspec_mfa:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec must set metadata['rubygems_mfa_required'] = 'true' (PRINCIPLES.md #18)"
            )
          end

          def check_metadata_uris
            missing = REQUIRED_METADATA.select { |key| @spec.metadata[key].to_s.empty? }
            missing.unshift("homepage") if @spec.homepage.to_s.empty?
            return if missing.empty?

            record(
              id: "gemspec_metadata_uris:#{@gem_name}",
              principle: 18,
              message: "#{@gem_name}.gemspec missing metadata keys: #{missing.join(", ")} (PRINCIPLES.md #18)"
            )
          end

          def check_diagnostics_wiring
            return unless @gem_name.end_with?("-sql")

            diag_rel = @spec.metadata["hanami_diagnostics"]
            if diag_rel.to_s.empty?
              record(
                id: "hanami_diagnostics_metadata:#{@gem_name}",
                principle: 20,
                message: "#{@gem_name}.gemspec must declare metadata['hanami_diagnostics'] (PRINCIPLES.md #20)"
              )
              return
            end

            check_diagnostics_files(diag_rel)
          end

          def check_diagnostics_files(diag_rel)
            unless (@gem_dir / diag_rel).exist?
              record(
                id: "hanami_diagnostics_file:#{@gem_name}",
                principle: 20,
                message: "#{@gem_name} declares hanami_diagnostics `#{diag_rel}` " \
                         "but file is missing (PRINCIPLES.md #20)"
              )
            end

            entry = @gem_dir / "lib/#{@gem_name.tr("-", "/")}.rb"
            if entry.exist? && !entry.read.include?("hanami_diagnostics")
              record(
                id: "hanami_diagnostics_zeitwerk_ignore:#{@gem_name}",
                principle: 20,
                message: "#{@gem_name} must ignore hanami_diagnostics.rb in gem_loader (PRINCIPLES.md #20)"
              )
            end

            return if @gem_dir.glob("spec/unit/**/*diagnostics*_spec.rb").any?

            record(
              id: "hanami_diagnostics_spec:#{@gem_name}",
              principle: 20,
              message: "#{@gem_name} is missing a unit spec for its Hanami diagnostics (PRINCIPLES.md #20)"
            )
          end
        end

        # Scans a gem's lib files with Prism for unconditional `require` calls missing from gemspec deps.
        class RequireScanner
          STDLIB_REQUIRES = %w[
            base64 benchmark cgi date digest erb etc fileutils forwardable io/console
            io/nonblock io/wait ipaddr json logger monitor net/http openssl optparse
            pathname pstore racc rbconfig rdoc securerandom set shellwords singleton
            socket stringio strscan tempfile time timeout tmpdir uri weakref yaml zlib
          ].freeze
          OPTIONAL_GEM_PREFIXES = %w[hanami rspec].freeze

          def initialize(root:, gem_dir:, spec:)
            @root = root
            @gem_dir = gem_dir
            @gem_name = spec.name
            @declared = spec.runtime_dependencies.map(&:name)
            @found = {}
          end

          def undeclared_requires
            unconditional_requires.reject { |req, _| allowed_require?(req) }
          end

          def self.rescues_load_error?(begin_node)
            rescue_clause = begin_node.rescue_clause
            while rescue_clause
              return true if rescue_clause.exceptions.any? { |exception| exception.slice.end_with?("LoadError") }

              rescue_clause = rescue_clause.subsequent
            end
            false
          end

          def self.extract_require_arg(node)
            return if node.receiver || node.name != :require

            arg = node.arguments&.arguments&.first
            arg.unescaped if arg.is_a?(Prism::StringNode)
          end

          def self.stdlib_or_self_require?(req, gem_name)
            top = req.split("/").first
            STDLIB_REQUIRES.include?(req) || STDLIB_REQUIRES.include?(top) ||
              (req.start_with?("mankai/") && req.tr("/", "-").start_with?(gem_name))
          end

          def self.optional_subpath?(req)
            top = req.split("/").first
            OPTIONAL_GEM_PREFIXES.include?(top) && req != top
          end

          private

          def unconditional_requires
            @found = {}
            @gem_dir.glob("lib/**/*.rb").sort.each do |file|
              rel = file.relative_path_from(@root).to_s
              collect_unconditional_requires(Prism.parse(file.read).value, rel)
            end
            @found
          end

          def collect_unconditional_requires(node, rel)
            return unless node
            return if node.is_a?(Prism::BeginNode) && self.class.rescues_load_error?(node)

            if node.is_a?(Prism::CallNode)
              req = self.class.extract_require_arg(node)
              @found[req] ||= rel if req
            end
            node.compact_child_nodes.each { |child| collect_unconditional_requires(child, rel) }
          end

          def allowed_require?(req)
            self.class.stdlib_or_self_require?(req, @gem_name) ||
              self.class.optional_subpath?(req) ||
              declared_dep?(req)
          end

          def declared_dep?(req)
            top = req.split("/").first
            @declared.any? do |dep|
              dep_path = dep.tr("-", "/")
              [dep, dep_path].include?(req) || [dep, dep_path].include?(top)
            end
          end
        end
      end
    end
  end
end
