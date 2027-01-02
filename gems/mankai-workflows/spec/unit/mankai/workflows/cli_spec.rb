# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "mankai/workflows/testing"

RSpec.describe "Mankai::Workflows::CLI" do
  before do
    unless defined?(Hanami::CLI::Commands::App::Command)
      hanami_mod = Object.const_defined?(:Hanami) ? Hanami : Object.const_set(:Hanami, Module.new)
      cli_mod = hanami_mod.const_defined?(:CLI) ? hanami_mod::CLI : hanami_mod.const_set(:CLI, Module.new)
      unless cli_mod.respond_to?(:register)
        cli_mod.define_singleton_method(:registered_commands) { @registered_commands ||= [] }
        cli_mod.define_singleton_method(:register) do |name, &block|
          prefix = Object.new
          prefix.define_singleton_method(:register) do |sub, klass|
            cli_mod.registered_commands << ["#{name} #{sub}", klass]
          end
          block&.call(prefix)
        end
      end
      cmds = cli_mod.const_defined?(:Commands) ? cli_mod::Commands : cli_mod.const_set(:Commands, Module.new)
      app_mod = cmds.const_defined?(:App) ? cmds::App : cmds.const_set(:App, Module.new)
      unless app_mod.const_defined?(:Command)
        base = Class.new do
          def self.desc(*) = nil
          def self.option(*) = nil
          def self.argument(*) = nil

          attr_reader :out, :app

          def initialize(out: StringIO.new, app: nil)
            @out = out
            @app = app
          end
        end
        app_mod.const_set(:Command, base)
      end
    end

    require "mankai/workflows/cli"
  end

  it "parses strict JSON objects for retry --input and rejects non-object payloads" do
    expect(Mankai::Workflows::CLI.parse_json_object!(nil)).to be_nil
    expect(Mankai::Workflows::CLI.parse_json_object!('{"user_id":1}')).to eq({"user_id" => 1})
    expect { Mankai::Workflows::CLI.parse_json_object!("[1,2]") }.to raise_error(
      Mankai::Workflows::ConfigurationError, /JSON object/
    )
    expect { Mankai::Workflows::CLI.parse_json_object!("{bad") }.to raise_error(
      Mankai::Workflows::ConfigurationError, /Invalid JSON/
    )
  end

  it "runs install additively and prints setup snippets without editing config/" do
    Dir.mktmpdir do |dir|
      installed = nil
      Mankai::Workflows::CLI.installers[:test_sql] = lambda do |root:, out:, table_prefix: "workflow_"|
        installed = [root, table_prefix]
        out.puts "Created migration"
      end

      fake_app = Data.define(:root).new(root: dir)
      out = StringIO.new
      cmd = Mankai::Workflows::CLI::Install.new(out: out, app: fake_app)
      cmd.call(backend: "test_sql", table_prefix: "wf_")

      expect(installed).to eq([dir, "wf_"])
      expect(out.string).to include("Mankai::Workflows::LIBRARY_JOBS")
      expect(out.string).to include("register_provider(:workflows")
      expect(Dir.exist?(File.join(dir, "config"))).to be(false)
    ensure
      Mankai::Workflows::CLI.installers.delete(:test_sql)
    end
  end

  it "executes list, show, history, export, cancel, terminate, and retry against the workflows client" do
    wf = Class.new(Mankai::Workflows::Workflow) do
      signal :go
      def run(n: 1)
        wait_for(:go)
        {"n" => n}
      end
    end

    env = Mankai::Workflows::Testing::Environment.new(workflows: {"demo" => wf})
    env.start("demo", id: "ord-7", n: 10).value!

    fake_app = Object.new
    fake_app.define_singleton_method(:start) { |_| nil }
    fake_app.define_singleton_method(:[]) { |_| env.client }

    list_out = StringIO.new
    Mankai::Workflows::CLI::List.new(out: list_out, app: fake_app).call
    expect(list_out.string).to include("ord-7")

    show_out = StringIO.new
    Mankai::Workflows::CLI::Show.new(out: show_out, app: fake_app).call(workflow_id: "ord-7")
    expect(JSON.parse(show_out.string)["status"]).to eq("waiting")

    hist_out = StringIO.new
    Mankai::Workflows::CLI::History.new(out: hist_out, app: fake_app).call(workflow_id: "ord-7")
    expect(hist_out.string).to include("WorkflowStarted")

    export_out = StringIO.new
    Mankai::Workflows::CLI::Export.new(out: export_out, app: fake_app).call(workflow_id: "ord-7")
    exported = export_out.string
    expect(Mankai::Workflows::Testing.replay(exported, wf)).to be_success

    term_out = StringIO.new
    Mankai::Workflows::CLI::Terminate.new(out: term_out, app: fake_app).call(workflow_id: "ord-7", reason: "ops")
    expect(term_out.string).to include("Terminated ord-7")

    retry_out = StringIO.new
    Mankai::Workflows::CLI::Retry.new(out: retry_out, app: fake_app).call(workflow_id: "ord-7", input: '{"n": 25}')
    expect(retry_out.string).to include("Started ord-7")

    cancel_out = StringIO.new
    Mankai::Workflows::CLI::Cancel.new(out: cancel_out, app: fake_app).call(workflow_id: "ord-7", reason: "stop")
    expect(cancel_out.string).to include("Cancellation requested for ord-7")
  end
end
