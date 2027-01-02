# frozen_string_literal: true

require "stringio"

RSpec.describe "Mankai::Jobs::CLI" do
  let(:registrations) { [] }
  let(:fake_command_class) do
    Class.new do
      def self.desc(_text = nil) = nil
      def self.option(*_args, **_kwargs) = nil

      attr_reader :app, :out

      def initialize(app: nil, out: StringIO.new)
        @app = app
        @out = out
      end
    end
  end

  let(:cli_cleanup) { [] }

  before do
    registered = registrations
    command_base = fake_command_class

    fake_app_commands = Module.new
    fake_app_commands.const_set(:Command, command_base)

    fake_commands = Module.new
    fake_commands.const_set(:App, fake_app_commands)

    fake_cli = Module.new do
      define_singleton_method(:register) do |prefix, &block|
        registrar = Object.new
        registrar.define_singleton_method(:register) do |subcommand, klass|
          registered << [prefix, subcommand, klass]
        end
        block.call(registrar)
      end
    end
    fake_cli.const_set(:Commands, fake_commands)

    fake_hanami = Module.new
    fake_hanami.const_set(:CLI, fake_cli)

    stub_const("Hanami", fake_hanami)

    unless Mankai::Jobs.const_defined?(:CLI, false)
      cli_cleanup << :remove
      load SPEC_ROOT.join("..", "lib", "mankai", "jobs", "cli.rb").to_s
    end
  end

  after do
    Mankai::Jobs.send(:remove_const, :CLI) if cli_cleanup.include?(:remove) && Mankai::Jobs.const_defined?(:CLI, false)
  end

  describe "command registration" do
    it "registers start, install, and clear under jobs" do
      expect(registrations).to eq([
        ["jobs", "start", Mankai::Jobs::CLI::Start],
        ["jobs", "install", Mankai::Jobs::CLI::Install],
        ["jobs", "clear", Mankai::Jobs::CLI::Clear]
      ])
    end
  end

  describe "InstallerRegistry" do
    subject(:registry) { Mankai::Jobs::CLI::InstallerRegistry.new }

    def fetch_with_early_return(target, key)
      target.fetch(key) do |missing_key|
        return [:early, missing_key, target.keys]
      end
    end

    it "supports re-entrant registry calls inside a fetch fallback block without deadlocking" do
      sql_installer = Object.new
      temp_installer = Object.new
      added_installer = Object.new
      registry[:sql] = sql_installer
      registry[:temp] = temp_installer

      observed = registry.fetch(:unknown) do |missing_key|
        keys_before = registry.keys
        via_brackets = registry[:sql]
        via_fetch = registry.fetch(:sql)
        registry[:added] = added_installer
        deleted = registry.delete(:temp)
        {
          missing_key: missing_key,
          keys_before: keys_before,
          via_brackets: via_brackets,
          via_fetch: via_fetch,
          deleted: deleted,
          keys_after: registry.keys
        }
      end

      expect(observed).to eq(
        missing_key: :unknown,
        keys_before: %i[sql temp],
        via_brackets: sql_installer,
        via_fetch: sql_installer,
        deleted: temp_installer,
        keys_after: %i[sql added]
      )
    end

    it "supports nested fetch fallback blocks yielding each missing key" do
      registry[:sql] = Object.new

      result = registry.fetch(:missing_outer) do |outer_key|
        registry.fetch(:missing_inner) do |inner_key|
          [outer_key, inner_key, registry.keys]
        end
      end

      expect(result).to eq([:missing_outer, :missing_inner, [:sql]])
    end

    it "returns existing truthy, nil, and false values without invoking the fallback or default" do
      installer = Object.new
      registry[:sql] = installer
      registry[:nil_value] = nil
      registry[:false_value] = false
      block_calls = 0

      expect(registry.fetch(:sql)).to equal(installer)
      expect(registry.fetch(:sql, :fallback)).to equal(installer)
      expect(registry.fetch(:sql) { block_calls += 1 }).to equal(installer)

      expect(registry.fetch(:nil_value)).to be_nil
      expect(registry.fetch(:nil_value, :fallback)).to be_nil
      expect(registry.fetch(:nil_value) { block_calls += 1 }).to be_nil

      expect(registry.fetch(:false_value)).to be(false)
      expect(registry.fetch(:false_value, :fallback)).to be(false)
      expect(registry.fetch(:false_value) { block_calls += 1 }).to be(false)

      expect(block_calls).to eq(0)
    end

    it "supports 2-arg defaults (including nil and false) and gives blocks precedence over defaults" do
      expect(registry.fetch(:missing, :fallback)).to eq(:fallback)
      expect(registry.fetch(:missing, nil)).to be_nil
      expect(registry.fetch(:missing, false)).to be(false)

      result = registry.fetch(:missing, :fallback) { |key| "from_block:#{key}" }
      expect(result).to eq("from_block:missing")
    end

    it "raises KeyError with receiver and key when missing with neither default nor block" do
      error = nil
      begin
        registry.fetch(:absent)
      rescue KeyError => exception
        error = exception
      end

      expect(error).to be_a(KeyError)
      expect(error.key).to eq(:absent)
      expect(error.receiver).to equal(registry)
      expect(error.message).to include(":absent")
    end

    it "leaves the mutex unlocked after a fallback block raises or executes a non-local return" do
      registry[:sql] = :existing

      expect do
        registry.fetch(:boom) { raise ArgumentError, "fallback failed" }
      end.to raise_error(ArgumentError, "fallback failed")

      expect(registry.keys).to eq([:sql])

      early = fetch_with_early_return(registry, :missing)
      expect(early).to eq([:early, :missing, [:sql]])

      registry[:after] = :ok
      expect(registry[:after]).to eq(:ok)
      expect(registry.keys).to eq(%i[sql after])
    end

    it "returns a defensive copy from keys" do
      registry[:sql] = :installer
      snapshot = registry.keys
      snapshot << :tampered

      expect(registry.keys).to eq([:sql])
    end

    it "releases the mutex before yielding so other threads are not blocked during fallback execution" do
      entered = Thread::Queue.new
      release = Thread::Queue.new
      other_installer = Object.new

      thread = Thread.new do
        registry.fetch(:missing) do |key|
          entered << key
          release.pop
          [:completed, key, registry.keys]
        end
      end

      expect(entered.pop).to eq(:missing)

      registry[:other] = other_installer
      expect(registry[:other]).to equal(other_installer)
      expect(registry.fetch(:other)).to equal(other_installer)
      expect(registry.keys).to eq([:other])
      expect(registry.delete(:other)).to equal(other_installer)
      expect(registry.keys).to eq([])

      release << true
      expect(thread.value).to eq([:completed, :missing, []])
    ensure
      release&.push(true)
      thread&.join
    end

    it "handles concurrent multi-threaded reads, writes, deletes, and re-entrant fetches safely" do
      registry[:seed] = :seed_installer
      start = Thread::Queue.new

      threads = Array.new(8) do |idx|
        Thread.new do
          start.pop
          50.times do |iter|
            key = :"worker_#{idx}_#{iter % 5}"
            registry[key] = idx
            registry[key]
            registry.keys
            registry.fetch(key) { |missing| registry.keys << missing }
            registry.fetch(:"missing_#{idx}_#{iter}") do |missing|
              [missing, registry[:seed], registry.keys.size]
            end
            registry.delete(key)
          end
        end
      end

      threads.size.times { start << true }
      threads.each(&:join)

      expect(registry[:seed]).to eq(:seed_installer)
      expect(registry.keys).to eq([:seed])
    end
  end

  describe "Install#call" do
    let(:out) { StringIO.new }
    let(:fake_app) { Struct.new(:root).new("/tmp/fake_app") }

    it "prints registered installers and returns cleanly for an unknown backend without deadlocking" do
      Mankai::Jobs::CLI.installers[:sql] = ->(**) { raise "should not run" }
      Mankai::Jobs::CLI.installers[:custom] = ->(**) { raise "should not run" }

      command = Mankai::Jobs::CLI::Install.new(app: fake_app, out: out)
      result = command.call(backend: "unknown")

      expect(result).to be_nil
      expect(out.string).to eq("Backend unknown needs no installation (installers: sql, custom)\n")
    end

    it "prints an empty installer list and returns cleanly when no installers are registered" do
      untouched_app = Object.new
      command = Mankai::Jobs::CLI::Install.new(app: untouched_app, out: out)
      result = command.call(backend: "unknown")

      expect(result).to be_nil
      expect(out.string).to eq("Backend unknown needs no installation (installers: )\n")
    end

    it "invokes a registered installer with root and out while omitting nil table_prefix" do
      received = nil
      Mankai::Jobs::CLI.installers[:sql] = ->(**kwargs) { received = kwargs }

      command = Mankai::Jobs::CLI::Install.new(app: fake_app, out: out)
      command.call(backend: "sql")

      expect(received).to eq(root: "/tmp/fake_app", out: out)
    end

    it "forwards table_prefix and ignores extra CLI kwargs when invoking a registered installer" do
      received = nil
      Mankai::Jobs::CLI.installers[:sql] = ->(**kwargs) { received = kwargs }

      command = Mankai::Jobs::CLI::Install.new(app: fake_app, out: out)
      command.call(backend: "sql", table_prefix: "myapp_", extra: true)

      expect(received).to eq(root: "/tmp/fake_app", out: out, table_prefix: "myapp_")
    end

    context "with Hanami 3.1 stdout output interface" do
      let(:fake_command_class) do
        Class.new do
          def self.desc(_text = nil) = nil
          def self.option(*_args, **_kwargs) = nil

          attr_reader :app, :stdout

          def initialize(app: nil, stdout: StringIO.new)
            @app = app
            @stdout = stdout
          end
        end
      end

      it "writes unknown backend output to stdout when out is not defined" do
        Mankai::Jobs::CLI.installers[:sql] = ->(**) { raise "should not run" }
        stdout = StringIO.new

        command = Mankai::Jobs::CLI::Install.new(app: fake_app, stdout: stdout)
        result = command.call(backend: "unknown")

        expect(result).to be_nil
        expect(stdout.string).to eq("Backend unknown needs no installation (installers: sql)\n")
      end
    end
  end
end
