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
          @violations = []
        end

        def call
          return [] unless @demo.directory?

          @violations = []
          check_auto_register_false
          check_spec_helper_prepare
          check_duplicate_js_asset
          @violations
        end

        private

        def record_violation(id:, principle:, message:)
          @violations << Violation.new(id: id, principle: principle, message: message)
        end

        def read_demo_file(rel)
          full_path = (@demo / rel).to_s
          File.read(full_path) if File.exist?(full_path)
        end

        def check_auto_register_false
          base_files = [*@demo.glob("app/*.rb"), *@demo.glob("slices/*/*.rb")].sort
          base_files.each do |file|
            next if file.read.include?("# auto_register: false")

            rel = file.relative_path_from(@root).to_s
            record_violation(
              id: "demo_auto_register_false:#{rel}",
              principle: 1,
              message: "#{rel} is a Hanami base class and must include `# auto_register: false` " \
                       "(PRINCIPLES.md #1)"
            )
          end
        end

        def check_spec_helper_prepare
          content = read_demo_file("spec/spec_helper.rb")
          return unless content
          return if content.include?('require "hanami/prepare"') && !content.include?('require "hanami/boot"')

          record_violation(
            id: "demo_spec_helper_prepare:examples/demo_app/spec/spec_helper.rb",
            principle: 16,
            message: "examples/demo_app/spec/spec_helper.rb must require `hanami/prepare` (not `hanami/boot`) " \
                     "(PRINCIPLES.md #16)"
          )
        end

        def check_duplicate_js_asset
          return unless (@demo / "app/assets/js/mankai-sockets.js").exist?

          gemfile = read_demo_file("Gemfile")
          return if gemfile&.include?("hanami-assets")

          record_violation(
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
