# frozen_string_literal: true

require "tmpdir"

RSpec.describe Mankai::Cache::Stores::File do
  subject(:store) { described_class.new(path: dir) }

  let(:dir) { Dir.mktmpdir("mankai-cache") }

  after { FileUtils.rm_rf(dir) }

  it_behaves_like "a mankai-cache store"

  it "stores entries in two levels of subdirectories named by the key's digest" do
    store.write("a", "1", expires_at: nil)
    digest = Digest::SHA256.hexdigest("a")
    expect(File).to exist(File.join(dir, digest[0, 2], digest[2, 2], digest))
  end

  it "leaves no temporary files behind" do
    store.write("a", "1", expires_at: nil)
    store.update("a") { |data| [data + "2", nil] }
    expect(Dir.glob("#{dir}/**/*.tmp")).to be_empty
  end

  it "clears only its own subdirectories" do
    File.write(File.join(dir, "keep.txt"), "mine")
    store.write("a", "1", expires_at: nil)
    store.clear
    expect(Dir.children(dir)).to eq(["keep.txt"])
  end

  it "deletes temporary and orphaned lock files left over from a crash" do
    store.write("a", "1", expires_at: nil)
    digest = Digest::SHA256.hexdigest("a")
    level = File.join(dir, digest[0, 2], digest[2, 2])
    stale = File.join(level, "#{digest}.abc.tmp")
    orphan = File.join(level, "#{"f" * 64}.lock")
    held = File.join(level, "#{digest}.lock")
    [stale, orphan, held].each { |file| File.write(file, "") }
    old = Time.now - 7200
    [stale, orphan, held].each { |file| File.utime(old, old, file) }

    store.cleanup(Time.now.to_f)

    expect(File).not_to exist(stale)
    expect(File).not_to exist(orphan)
    expect(File).to exist(held)
    expect(store.read("a")).to eq("1")
  end

  it "locks the lock file again when cleanup deleted it between open and lock" do
    digest = Digest::SHA256.hexdigest("n")
    lock_path = File.join(dir, digest[0, 2], digest[2, 2], "#{digest}.lock")
    locks = 0
    allow_any_instance_of(File).to receive(:flock).and_wrap_original do |original, *args|
      locks += 1
      # Cleanup deletes the file after this process opened it, before it locks it.
      File.delete(lock_path) if locks == 1
      original.call(*args)
    end

    store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] }
    expect(locks).to eq(2)
    expect(File).to exist(lock_path)
    expect(store.read("n")).to eq("1")
  end

  it "increments safely from several processes" do
    path = dir
    pids = 4.times.map do
      fork do
        child = described_class.new(path: path)
        50.times { child.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] } }
        exit!(0)
      end
    end
    statuses = pids.map { |pid| Process.wait2(pid).last }
    expect(statuses).to all(be_success)
    expect(store.read("n")).to eq("200")
  end
end
