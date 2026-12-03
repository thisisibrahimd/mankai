# frozen_string_literal: true

require "tmpdir"
require "fileutils"

RSpec.describe Mankai::Jobs::Reloader do
  let(:app_class) do
    Struct.new(:root, :reloads, :code_reloading) do
      def reload
        self.reloads += 1
      end

      def config
        Struct.new(:code_reloading).new(code_reloading)
      end
    end
  end

  it "reloads only when watched files change" do
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "app/jobs"))
      file = File.join(root, "app/jobs/a.rb")
      File.write(file, "1")
      app = app_class.new(root, 0, true)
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

  it "is unavailable without code reloading or Hanami.app.reload" do
    expect(described_class.for(app_class.new("/tmp", 0, false))).to be_nil
    expect(described_class.for(Struct.new(:root).new("/tmp"))).to be_nil
  end
end
