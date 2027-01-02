# frozen_string_literal: true

require "tmpdir"
require "fileutils"
require_relative "spec_helper"

RSpec.describe Mankai::Principles::Checker do
  def write_file(root, rel, content)
    path = File.join(root, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  describe Mankai::Principles::Baseline do
    it "passes when all violations match the baseline and fails on new or stale entries" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "baseline.yml")
        baseline = described_class.new(path)
        v1 = Mankai::Principles::Violation.new(id: "check:one", principle: 1, message: "first")
        v2 = Mankai::Principles::Violation.new(id: "check:two", principle: 2, message: "second")

        baseline.write([v1])

        expect(baseline.evaluate([v1])).to be_ok
        expect(baseline.evaluate([v1]).baselined_count).to eq(1)

        with_new = baseline.evaluate([v1, v2])
        expect(with_new).not_to be_ok
        expect(with_new.new_violations).to eq([v2])

        with_stale = baseline.evaluate([])
        expect(with_stale).not_to be_ok
        expect(with_stale.stale_entries).to eq(["check:one"])

        strict = described_class::Evaluation.strict([v1])
        expect(strict).not_to be_ok
        expect(strict.new_violations).to eq([v1])
      end
    end
  end

  describe Mankai::Principles::Checks::DemoAppChecks do
    it "detects missing auto_register: false, hanami/boot in spec_helper, and duplicate js asset" do
      Dir.mktmpdir do |dir|
        write_file(dir, "examples/demo_app/app/action.rb", "class Action; end\n")
        write_file(dir, "examples/demo_app/spec/spec_helper.rb", "require \"hanami/boot\"\n")
        write_file(dir, "examples/demo_app/Gemfile", "gem \"hanami\"\n")
        write_file(dir, "examples/demo_app/app/assets/js/mankai-sockets.js", "export {}\n")

        ids = described_class.new(dir).call.map(&:id)
        expect(ids).to contain_exactly(
          "demo_auto_register_false:examples/demo_app/app/action.rb",
          "demo_spec_helper_prepare:examples/demo_app/spec/spec_helper.rb",
          "demo_unused_js_copy:examples/demo_app/app/assets/js/mankai-sockets.js"
        )
      end
    end

    it "passes when demo app files follow principles" do
      Dir.mktmpdir do |dir|
        write_file(dir, "examples/demo_app/app/action.rb", "# auto_register: false\nclass Action; end\n")
        write_file(dir, "examples/demo_app/spec/spec_helper.rb", "require \"hanami/prepare\"\n")
        write_file(dir, "examples/demo_app/Gemfile", "gem \"hanami\"\n")

        expect(described_class.new(dir).call).to be_empty
      end
    end
  end

  describe Mankai::Principles::Checks::DocsAndRepoChecks do
    it "flags README ENV snippets, missing event docs, changie dates, JS globals, and marshal default" do
      Dir.mktmpdir do |dir|
        write_file(dir, "gems/mankai-jobs/README.md", <<~MD)
          ```ruby
          config.backend = Foo.backend(url: ENV["REDIS_URL"])
          ```
        MD
        write_file(dir, "gems/mankai-jobs/lib/mankai/jobs/instrumenter.rb", "EVENTS = %i[enqueue].freeze\n")
        write_file(dir, "gems/mankai-jobs/.changie.yaml", "versionFormat: '## [{{.Version}}]'\n")
        write_file(dir, "gems/mankai-sockets/js/mankai-sockets.js", "window.Mankai = {};\n")
        write_file(dir, "gems/mankai-cache/lib/mankai/cache/coder.rb", "def initialize(serializer: :marshal); end\n")

        ids = described_class.new(dir).call.map(&:id)
        expect(ids).to include(
          "readme_no_env_in_provider:gems/mankai-jobs/README.md",
          "readme_event_documented:mankai-jobs:mankai.jobs.enqueue",
          "changie_release_date:gems/mankai-jobs/.changie.yaml",
          "js_esm_exports:gems/mankai-sockets/js/mankai-sockets.js",
          "js_no_globals:gems/mankai-sockets/js/mankai-sockets.js",
          "cache_default_serializer_json:gems/mankai-cache/lib/mankai/cache/coder.rb"
        )
      end
    end

    it "accepts a multi-line Coder#initialize defaulting serializer to :json" do
      Dir.mktmpdir do |dir|
        write_file(dir, "gems/mankai-cache/lib/mankai/cache/coder.rb", <<~RUBY)
          def initialize(
            serializer: :json,
            compress: true
          )
          end
        RUBY

        ids = described_class.new(dir).call.map(&:id)
        expect(ids).not_to include("cache_default_serializer_json:gems/mankai-cache/lib/mankai/cache/coder.rb")
      end
    end
  end

  describe Mankai::Principles::Checks::GemspecChecks do
    it "flags hanami runtime deps, server deps, wrong authors, undeclared requires, and missing diagnostics" do
      Dir.mktmpdir do |dir|
        write_file(dir, "gems/mankai-demo-sql/mankai-demo-sql.gemspec", <<~RUBY)
          Gem::Specification.new do |spec|
            spec.name = "mankai-demo-sql"
            spec.version = "0.1.0"
            spec.authors = ["Someone Else"]
            spec.summary = "test"
            spec.homepage = "https://example.com"
            spec.files = ["lib/mankai/demo/sql.rb", "spec/foo_spec.rb"]
            spec.required_ruby_version = ">= 3.1"
            spec.add_runtime_dependency "hanami", "~> 3.0"
            spec.add_runtime_dependency "puma", "~> 6.0"
          end
        RUBY
        write_file(dir, "gems/mankai-demo-sql/lib/mankai/demo/sql.rb", <<~RUBY)
          require "dry/schema"
          Puma::Server
        RUBY

        ids = described_class.new(dir).call.map(&:id)
        expect(ids).to include(
          "gemspec_no_hanami_dep:mankai-demo-sql:hanami",
          "gemspec_no_server_dep:mankai-demo-sql:puma",
          "no_server_coupling:gems/mankai-demo-sql/lib/mankai/demo/sql.rb",
          "gemspec_clean_files:mankai-demo-sql",
          "gemspec_declared_require:mankai-demo-sql:dry/schema",
          "gemspec_sql_pins_core:mankai-demo-sql",
          "gemspec_authors:mankai-demo-sql",
          "gemspec_ruby_version:mankai-demo-sql",
          "gemspec_mfa:mankai-demo-sql",
          "gemspec_metadata_uris:mankai-demo-sql",
          "hanami_diagnostics_metadata:mankai-demo-sql"
        )
      end
    end
  end
end
