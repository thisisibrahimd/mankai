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
    allow(File).to receive(:open).and_wrap_original do |open_orig, *open_args, **open_kwargs, &blk|
      stub_lock = lambda do |file|
        if open_args.first == lock_path
          allow(file).to receive(:flock).and_wrap_original do |flock_orig, *flock_args|
            locks += 1
            # Cleanup deletes the file after this process opened it, before it locks it.
            File.delete(lock_path) if locks == 1
            flock_orig.call(*flock_args)
          end
        end
        file
      end
      if blk
        open_orig.call(*open_args, **open_kwargs) { |file| blk.call(stub_lock.call(file)) }
      else
        stub_lock.call(open_orig.call(*open_args, **open_kwargs))
      end
    end

    store.update("n") { |data| [(Integer(data || "0") + 1).to_s, nil] }
    expect(locks).to eq(2)
    expect(File).to exist(lock_path)
    expect(store.read("n")).to eq("1")
  end

  it "increments safely from several processes" do
    path = dir
    pids = Array.new(4) do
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

  it "rejects nil, blank, NUL-byte, non-String, and invalid-encoding paths with ConfigurationError" do
    invalid_paths = [
      nil,
      "",
      "   ",
      123,
      false,
      :cache,
      "#{dir}\0bad",
      Pathname.new(""),
      "#{dir}/bad".encode("UTF-16BE"),
      "#{dir}/\xFF".dup.force_encoding("UTF-8"),
      "#{dir}/\xFF".b,
      "~mankai_nonexistent_user_xyz/cache"
    ]

    invalid_paths.each do |bad|
      expect { described_class.new(path: bad) }.to raise_error(Mankai::Cache::ConfigurationError, /path/)
    end
  end

  it "accepts a valid Pathname and freezes the expanded path" do
    pathname_store = described_class.new(path: Pathname.new(dir))
    expect(pathname_store.path).to eq(File.expand_path(dir))
    expect(pathname_store.path).to be_frozen
  end

  it "cleans up expired and leftover files when path contains glob metacharacters" do
    tricky = File.join(dir, "[cache]{1,2}*?")
    FileUtils.mkdir_p(tricky)
    tricky_store = described_class.new(path: tricky)

    tricky_store.write("expired", "old", expires_at: 10.0)
    tricky_store.write("live", "new", expires_at: 10_000.0)
    digest = Digest::SHA256.hexdigest("live")
    stale = File.join(tricky, digest[0, 2], digest[2, 2], "#{digest}.stale.tmp")
    File.write(stale, "tmp")
    old_time = Time.at(10)
    File.utime(old_time, old_time, stale)

    expect(tricky_store.cleanup(50.0 + described_class::LEFTOVER_AGE)).to eq(1)
    expect(tricky_store.read("expired")).to be_nil
    expect(tricky_store.read("live")).to eq("new")
    expect(File).not_to exist(stale)
  end

  it "ignores symlinked and non-hex subdirectories during cleanup" do
    outside = Dir.mktmpdir("mankai-outside")
    victim = File.join(outside, "keep.txt")
    File.write(victim, "precious")
    old_time = Time.at(10)
    File.utime(old_time, old_time, victim)

    level1 = File.join(dir, "ab")
    FileUtils.mkdir_p(level1)
    File.symlink(outside, File.join(level1, "cd"))
    File.symlink(outside, File.join(dir, "ef"))
    non_hex = File.join(level1, "notes")
    FileUtils.mkdir_p(non_hex)
    note = File.join(non_hex, "readme.txt")
    File.write(note, "keep")
    File.utime(old_time, old_time, note)

    store.cleanup(50.0 + described_class::LEFTOVER_AGE)

    expect(File).to exist(victim)
    expect(File).to exist(note)
  ensure
    FileUtils.rm_rf(outside)
  end

  it "recovers when clear removes the directory during update locking" do
    locks = 0
    allow(File).to receive(:open).and_wrap_original do |open_orig, *open_args, **open_kwargs, &blk|
      stub_lock = lambda do |file|
        if open_args.first.to_s.end_with?(".lock")
          allow(file).to receive(:flock).and_wrap_original do |flock_orig, *flock_args|
            locks += 1
            store.clear if locks == 1
            flock_orig.call(*flock_args)
          end
        end
        file
      end
      if blk
        open_orig.call(*open_args, **open_kwargs) { |file| blk.call(stub_lock.call(file)) }
      else
        stub_lock.call(open_orig.call(*open_args, **open_kwargs))
      end
    end

    store.update("counter") { |data| [(Integer(data || "0") + 1).to_s, nil] }
    expect(locks).to eq(2)
    expect(store.read("counter")).to eq("1")
  end

  it "propagates Errno::ENOENT raised inside the update block without retrying" do
    calls = 0
    expect do
      store.update("counter") do |_data|
        calls += 1
        raise Errno::ENOENT, "missing user file"
      end
    end.to raise_error(Errno::ENOENT, /missing user file/)
    expect(calls).to eq(1)
  end

  it "bounds retries when lock acquisition persistently fails with ENOENT" do
    digest = Digest::SHA256.hexdigest("dangling")
    level = File.join(dir, digest[0, 2], digest[2, 2])
    FileUtils.mkdir_p(level)
    File.symlink(File.join(dir, "no_such_dir", "target"), File.join(level, "#{digest}.lock"))

    expect { store.update("dangling") { |_data| ["v", nil] } }.to raise_error(Errno::ENOENT)
  end

  it "recovers when clear removes the directory between temp write and rename" do
    renames = 0
    allow(File).to receive(:rename).and_wrap_original do |original, src, dst|
      renames += 1
      if renames == 1
        store.clear
        raise Errno::ENOENT, "cleared"
      end
      original.call(src, dst)
    end

    expect(store.write("a", "1", expires_at: nil)).to be(true)
    expect(renames).to eq(2)
    expect(store.read("a")).to eq("1")
  end

  it "creates cache entries and lock files with 0600 permissions" do
    store.update("secret") { |_data| ["value", nil] }
    digest = Digest::SHA256.hexdigest("secret")
    entry = File.join(dir, digest[0, 2], digest[2, 2], digest)
    lock = "#{entry}.lock"

    expect(File.stat(entry).mode & 0o777).to eq(0o600)
    expect(File.stat(lock).mode & 0o777).to eq(0o600)
  end
end
