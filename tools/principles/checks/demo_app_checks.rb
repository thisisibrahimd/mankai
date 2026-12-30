# frozen_string_literal: true

require "pathname"

module Mankai
  module Principles
    module Checks
      # Structural checks for `examples/demo_app`.
      # Enforces PRINCIPLES.md #1, #6, #16, and #18.
      class DemoAppChecks
        def initialize(root)
          @root = Pathname(root)
          @demo = @root / "examples/demo_app"
        end

        def call
          return [] unless @demo.directory?

          violations = []
          check_auto_register_false(violations)
          check_spec_helper_prepare(violations)
          check_duplicate_js_asset(violations)
          violations
        end

        private

        def check_auto_register_false(violations)
          base_files = [*@demo.glob("app/*.rb"), *@demo.glob("slices/*/*.rb")].sort
          base_files.each do |file|
            content = file.read
            next if content.include?("# auto_register: false")

            rel = file.relative_path_from(@root).to_s
            violations << Violation.new(
              id: "demo_auto_register_false:#{rel}",
              principle: 1,
              message: "#{rel} is a Hanami base class and must include `# auto_register: false` " \
                       "(PRINCIPLES.md #1)"
            )
          end
        end

        def check_spec_helper_prepare(violations)
          spec_helper = @demo / "spec/spec_helper.rb"
          return unless spec_helper.exist?

          content = spec_helper.read
          return if content.include?('require "hanami/prepare"') && !content.include?('require "hanami/boot"')

          violations << Violation.new(
            id: "demo_spec_helper_prepare:examples/demo_app/spec/spec_helper.rb",
            principle: 16,
            message: "examples/demo_app/spec/spec_helper.rb must require `hanami/prepare` (not `hanami/boot`) " \
                     "(PRINCIPLES.md #16)"
          )
        end

        def check_duplicate_js_asset(violations)
          dup_js = @demo / "app/assets/js/mankai-sockets.js"
          gemfile = @demo / "Gemfile"
          return unless dup_js.exist?
          return if gemfile.exist? && gemfile.read.include?("hanami-assets")

          violations << Violation.new(
            id: "demo_unused_js_copy:examples/demo_app/app/assets/js/mankai-sockets.js",
            principle: 18,
            message: "examples/demo_app/app/assets/js/mankai-sockets.js is an unused duplicate while " \
                     "hanami-assets is not installed (PRINCIPLES.md #18)"
          )
        end
      end
    end
  end
end
