# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe RuboCop::Cop::Mankai::ProviderLifecycle, :config do
  it "registers offenses when ProviderSource omits prepare/start/stop or spawns Thread.new in start" do
    expect_offense(<<~RUBY, "gems/mankai-cache/lib/mankai/cache/provider_source.rb")
      class ProviderSource
            ^^^^^^^^^^^^^^ `ProviderSource` must define `#prepare` lifecycle hook (PRINCIPLES.md #9).
        def start
          Thread.new { work }
          ^^^^^^^^^^ Do not spawn `Thread.new` in `ProviderSource#start`; start background loops explicitly (PRINCIPLES.md #9).
        end

        def stop; end
      end
    RUBY
  end

  it "registers an offense when a backend spawns Thread.new in initialize" do
    expect_offense(<<~RUBY, "gems/mankai-jobs/lib/mankai/jobs/backends/async.rb")
      class Async
        def initialize
          Thread.new { work }
          ^^^^^^^^^^ Do not spawn `Thread.new` in `backend #initialize`; start background loops explicitly (PRINCIPLES.md #9).
        end
      end
    RUBY
  end

  it "allows ProviderSource defining prepare, start, and stop without background threads" do
    expect_no_offenses(<<~RUBY, "gems/mankai-cache/lib/mankai/cache/provider_source.rb")
      class ProviderSource
        def prepare; end
        def start; end
        def stop; end
      end
    RUBY
  end
end
