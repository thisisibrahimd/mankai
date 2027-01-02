# frozen_string_literal: true

RSpec.describe Mankai::Cache::Key do
  describe ".expand" do
    it "turns simple values into strings" do
      expect(described_class.expand("a")).to eq("a")
      expect(described_class.expand(:a)).to eq("a")
      expect(described_class.expand(12)).to eq("12")
      expect(described_class.expand(nil)).to eq("")
      expect(described_class.expand(Date.new(2026, 1, 2))).to eq("2026-01-02")
      expect(described_class.expand(Time.utc(2026, 1, 2, 3, 4, 5.5r))).to eq("20260102030405500000")
    end

    it "does not change the Time it is given" do
      time = Time.new(2026, 1, 2, 3, 4, 5, "+02:00")
      expect(described_class.expand(time)).to eq("20260102010405000000")
      expect(time.utc_offset).to eq(7200)
    end

    it "joins arrays and sorted hashes, expanding hash keys too" do
      book = CacheSpecHelpers::Book.new(3, Time.now)
      expect(described_class.expand(["books", 1, [:en]])).to eq("books/1/en")
      expect(described_class.expand({page: 2, locale: "en"})).to eq("locale=en/page=2")
      expect(described_class.expand({book => "card"})).to eq("books/3=card")
    end

    it "uses cache_key" do
      expect(described_class.expand(["views", CacheSpecHelpers::Book.new(3, Time.now)])).to eq("views/books/3")
    end

    it "refuses objects without a cache key, including hash keys" do
      expect { described_class.expand(Object.new) }.to raise_error(Mankai::Cache::InvalidKeyError, /cache_key/)
      expect { described_class.expand({Object.new => 1}) }.to raise_error(Mankai::Cache::InvalidKeyError, /cache_key/)
    end
  end

  describe ".version" do
    it "joins the versions of the parts that have one, including inside hashes" do
      first = CacheSpecHelpers::Book.new(1, Time.at(100))
      second = CacheSpecHelpers::Book.new(2, Time.at(200))
      expect(described_class.version(["list", first, second])).to eq("100/200")
      expect(described_class.version({b: second, a: first})).to eq("100/200")
      expect(described_class.version({first => [second]})).to eq("100/200")
      expect(described_class.version({page: 1})).to be_nil
      expect(described_class.version(["list"])).to be_nil
      expect(described_class.version("a")).to be_nil
    end
  end

  it "preserves the single-argument signature when callers pass hash entries as keywords" do
    expect(described_class.expand(page: 2, locale: "en")).to eq("locale=en/page=2")
    expect(described_class.version(page: 2)).to be_nil
  end

  it "rejects circular references and excessive nesting depth while allowing shared DAGs" do
    cyclic_array = []
    cyclic_array << cyclic_array
    cyclic_hash = {}
    cyclic_hash[:self] = cyclic_hash
    cyclic_hash_key = {}
    cyclic_hash_key[cyclic_hash_key] = 1

    expect { described_class.expand(cyclic_array) }.to raise_error(Mankai::Cache::InvalidKeyError, /circular/)
    expect { described_class.expand(cyclic_hash) }.to raise_error(Mankai::Cache::InvalidKeyError, /circular/)
    expect { described_class.version(cyclic_array) }.to raise_error(Mankai::Cache::InvalidKeyError, /circular/)
    expect { described_class.version(cyclic_hash) }.to raise_error(Mankai::Cache::InvalidKeyError, /circular/)
    expect { described_class.version(cyclic_hash_key) }.to raise_error(Mankai::Cache::InvalidKeyError, /circular/)

    deep = "leaf"
    70.times { deep = [deep] }
    expect { described_class.expand(deep) }.to raise_error(Mankai::Cache::InvalidKeyError, /depth/)
    expect { described_class.version(deep) }.to raise_error(Mankai::Cache::InvalidKeyError, /depth/)

    book = CacheSpecHelpers::Book.new(1, Time.at(100))
    shared = [book]
    expect(described_class.expand([shared, shared])).to eq("books/1/books/1")
    expect(described_class.version([shared, shared])).to eq("100/100")
  end

  it "normalizes valid non-UTF-8 strings and namespaces and rejects invalid encodings or non-ASCII binary keys" do
    utf16 = "café".encode("UTF-16BE")
    latin1 = "café".encode("ISO-8859-1")
    ascii_bin = "plain".b
    expect(described_class.expand(utf16)).to eq("café")
    expect(described_class.expand(latin1)).to eq("café")
    expect(described_class.expand(ascii_bin)).to eq("plain")

    cache = Mankai::Cache.new(namespace: "ns".encode("UTF-16BE"))
    expect(cache.key_for(utf16)).to eq("ns:café")

    bad_utf8 = "\xFF".dup.force_encoding("UTF-8")
    non_ascii_bin = "\xFF".b
    expect { described_class.expand(bad_utf8) }.to raise_error(Mankai::Cache::InvalidKeyError)
    expect { described_class.expand(non_ascii_bin) }.to raise_error(Mankai::Cache::InvalidKeyError)
    expect { cache.key_for(bad_utf8) }.to raise_error(Mankai::Cache::InvalidKeyError)
    expect { Mankai::Cache.new(namespace: bad_utf8).key_for("a") }.to raise_error(Mankai::Cache::InvalidKeyError)
  end
end
