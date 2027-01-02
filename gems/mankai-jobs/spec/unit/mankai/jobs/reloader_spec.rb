# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Mankai::Jobs::Reloader do
  let(:reloading_config_class) { Struct.new(:enabled, :watch_dirs) }

  let(:app_class) do
    reloading_cls = reloading_config_class
    Struct.new(:root, :reloads, :reloading_enabled, :watch_dirs) do
      def reload
        self.reloads += 1
      end

      define_method(:config) do
        reloading = reloading_cls.new(reloading_enabled, watch_dirs)
        Struct.new(:reloading).new(reloading)
      end
    end
  end

  it "reloads only when watched files change using Hanami 3.1 config.reloading.enabled" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app/jobs"))
      file = File.join(root, "app/jobs/a.rb")
      File.write(file, "1")
      app = app_class.new(root, 0, true, nil)
      reloader = described_class.for(app)

      expect(reloader.changed?).to be(false)
      expect(reloader.call).to be(false)

      File.write(File.join(root, "app/jobs/b.rb"), "2")
      File.write(File.join(root, "README.md"), "not watched")
      expect(reloader.changed?).to be(true)
      expect(reloader.call).to be(true)
      expect(reloader.call).to be(false)
      expect(app.reloads).to eq(1)

      File.utime(Time.now + 5, Time.now + 5, file)
      expect(reloader.call).to be(true)
    end
  end

  it "honors config.reloading.watch_dirs when configured" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "custom"))
      FileUtils.mkdir_p(File.join(root, "app"))
      app = app_class.new(root, 0, true, ["custom"])
      reloader = described_class.for(app)

      File.write(File.join(root, "app/ignored.rb"), "1")
      expect(reloader.changed?).to be(false)

      File.write(File.join(root, "custom/watched.rb"), "2")
      expect(reloader.changed?).to be(true)
      expect(reloader.call).to be(true)
      expect(app.reloads).to eq(1)
    end
  end

  it "warns with structured fields when restart-required files change instead of silently reloading" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "config/settings"))
      File.write(File.join(root, "config/app.rb"), "1")
      entries = []
      structured_logger = Class.new do
        define_method(:tagged) do |tag, &block|
          @tag = tag
          block.call
        ensure
          @tag = nil
        end
        define_method(:warn) { |msg, **kwargs| entries << [:warn, @tag, msg, kwargs] }
        define_method(:info) { |msg, **kwargs| entries << [:info, @tag, msg, kwargs] }
      end.new

      app = app_class.new(root, 0, true, nil)
      reloader = described_class.for(app, logger: structured_logger)

      File.write(File.join(root, "config/app.rb"), "2")
      File.utime(Time.now + 5, Time.now + 5, File.join(root, "config/app.rb"))
      expect(reloader.changed?).to be(true)
      expect(reloader.call).to be(false)
      expect(app.reloads).to eq(0)
      expect(entries).to eq([[:warn, "mankai-jobs", "restart required", {files: "config/app.rb"}]])
      expect(reloader.changed?).to be(false)
    end
  end

  it "emits structured reload logs when the logger supports kwargs and tagged" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app"))
      entries = []
      structured_logger = Class.new do
        define_method(:tagged) do |tag, &block|
          @tag = tag
          block.call
        ensure
          @tag = nil
        end
        define_method(:info) { |msg, **kwargs| entries << [@tag, msg, kwargs] }
      end.new

      app = app_class.new(root, 0, true, nil)
      reloader = described_class.for(app, logger: structured_logger)
      File.write(File.join(root, "app/new.rb"), "1")

      expect(reloader.call).to be(true)
      expect(entries.size).to eq(1)
      expect(entries.first[0..1]).to eq(["mankai-jobs", "reloaded code"])
      expect(entries.first[2]).to include(:duration_ms)
    end
  end

  it "is unavailable without reloading enabled or Hanami.app.reload" do
    expect(described_class.for(app_class.new("/tmp", 0, false, nil))).to be_nil
    expect(described_class.for(Struct.new(:root).new("/tmp"))).to be_nil
  end

  it "does not hold its mutex during @app.reload, handles glob metacharacters in root, and ignores symlink loops" do
    Dir.mktmpdir do |outer|
      root = File.join(outer, "app[1]")
      FileUtils.mkdir_p(File.join(root, "app"))
      File.write(File.join(root, "app/job.rb"), "1")
      File.symlink(File.join(root, "app/loop.rb"), File.join(root, "app/loop.rb"))

      reloader = nil
      changed_during_reload = nil
      reloading_app = Object.new
      reloading_app.define_singleton_method(:reload) do
        changed_during_reload = reloader.changed?
      end
      reloader = described_class.new(app: reloading_app, root: root)

      expect(reloader.changed?).to be(false)
      File.write(File.join(root, "app/added.rb"), "2")
      expect(reloader.changed?).to be(true)
      expect(reloader.call).to be(true)
      expect(changed_during_reload).to be(true)
      expect(reloader.changed?).to be(false)
    end
  end

  it "resets @reloading if Logging.warn or @app.reload raises and serializes concurrent reloads without stale overwrites" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app"))
      FileUtils.mkdir_p(File.join(root, "config"))
      File.write(File.join(root, "app/a.rb"), "1")
      File.write(File.join(root, "config/app.rb"), "1")

      fail_warn = true
      flaky_logger = Object.new
      flaky_logger.define_singleton_method(:warn) { |_msg| raise "logger down" if fail_warn }
      flaky_logger.define_singleton_method(:info) { |_msg| nil }

      entered = Queue.new
      release = Queue.new
      reloads = 0
      fail_reload = false
      app = Object.new
      app.define_singleton_method(:reload) do
        reloads += 1
        raise "reload failed" if fail_reload

        entered << reloads
        release.pop
      end

      reloader = described_class.new(app: app, root: root, logger: flaky_logger)

      File.write(File.join(root, "app/a.rb"), "2")
      File.utime(Time.now + 5, Time.now + 5, File.join(root, "app/a.rb"))
      File.write(File.join(root, "config/app.rb"), "2")
      File.utime(Time.now + 5, Time.now + 5, File.join(root, "config/app.rb"))

      expect { reloader.call }.to raise_error(RuntimeError, "logger down")

      fail_warn = false
      fail_reload = true
      expect { reloader.call }.to raise_error(RuntimeError, "reload failed")

      fail_reload = false
      t1 = Thread.new { reloader.call }
      expect(entered.pop(timeout: 2)).to eq(2)
      t2 = Thread.new { reloader.call }
      Thread.pass until t2.status == "sleep"
      release << true

      expect(t1.value).to be(true)
      expect(t2.value).to be(false)
      expect(reloads).to eq(2)
    end
  end
end
