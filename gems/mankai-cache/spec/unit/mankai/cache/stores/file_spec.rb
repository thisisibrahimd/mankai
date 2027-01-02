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

  it "deletes epoch 0 and pre-1970 entries on cleanup while keeping nil and future entries" do
    store.write("epoch", "1", expires_at: 0.0)
    store.write("pre_epoch", "2", expires_at: -100.0)
    store.write("future", "3", expires_at: 1_700_000_060.0)
    store.write("forever", "4", expires_at: nil)

    expect(store.cleanup(1_700_000_000.0)).to eq(2)
    expect(store.read("epoch")).to be_nil
    expect(store.read("pre_epoch")).to be_nil
    expect(store.read("future")).to eq("3")
    expect(store.read("forever")).to eq("4")
  end

  it "cleans up entries at exact negative and epoch 0 boundaries" do
    store.write("epoch", "1", expires_at: 0.0)
    store.write("pre_epoch", "2", expires_at: -100.0)
    store.write("forever", "3", expires_at: nil)

    expect(store.cleanup(-200.0)).to eq(0)
    expect(store.read("pre_epoch")).to eq("2")
    expect(store.read("epoch")).to eq("1")

    expect(store.cleanup(-100.0)).to eq(1)
    expect(store.read("pre_epoch")).to be_nil
    expect(store.read("epoch")).to eq("1")

    expect(store.cleanup(-1.0)).to eq(0)
    expect(store.read("epoch")).to eq("1")

    expect(store.cleanup(0.0)).to eq(1)
    expect(store.read("epoch")).to be_nil
    expect(store.read("forever")).to eq("3")
  end

  it "rejects non-finite, Complex, and non-numeric expires_at without creating files" do
    invalid = [Float::NAN, Float::INFINITY, -Float::INFINITY, Complex(1, 0), Complex(0, 1), 10**400, false, "10"]

    invalid.each do |bad|
      expect { store.write("bad", "1", expires_at: bad) }.to raise_error(ArgumentError, /expires_at/)
    end

    expect(Dir.children(dir)).to be_empty
  end

  it "handles truncated and corrupted NaN-header files during cleanup without crashing" do
    store.write("trunc", "1", expires_at: nil)
    store.write("nan", "2", expires_at: nil)
    trunc_digest = Digest::SHA256.hexdigest("trunc")
    nan_digest = Digest::SHA256.hexdigest("nan")
    trunc_path = File.join(dir, trunc_digest[0, 2], trunc_digest[2, 2], trunc_digest)
    nan_path = File.join(dir, nan_digest[0, 2], nan_digest[2, 2], nan_digest)

    File.binwrite(trunc_path, "abc")
    File.binwrite(nan_path, [Float::NAN].pack("G") + "payload")

    expect(store.cleanup(1_700_000_000.0)).to eq(0)
    expect(store.read("trunc")).to be_nil
    expect(store.read("nan")).to eq("payload")
  end

  it "expires and cleans up Time.at(0) and pre-1970 entries end-to-end through Cache" do
    clock = FakeClock.new
    cache = Mankai::Cache.new(store: store, clock: clock)

    cache.write("epoch", "a", expires_at: Time.at(0))
    cache.write("pre_epoch", "b", expires_at: Time.at(-100))
    cache.write("forever", "c", expires_at: nil)

    expect(cache.read("epoch")).to be_nil
    expect(cache.read("pre_epoch")).to be_nil
    expect(cache.read("forever")).to eq("c")

    expect(cache.cleanup).to eq(2)
    expect(store.read(cache.key_for("epoch"))).to be_nil
    expect(store.read(cache.key_for("pre_epoch"))).to be_nil
    expect(cache.read("forever")).to eq("c")
  end
end
