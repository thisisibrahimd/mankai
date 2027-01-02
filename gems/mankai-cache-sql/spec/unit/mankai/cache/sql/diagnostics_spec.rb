# frozen_string_literal: true

RSpec.describe Mankai::Cache::SQL::Diagnostics do
  describe Mankai::Cache::SQL::Diagnostics::MissingTables do
    it "applies to missing mankai-cache-sql tables across SQLite, PostgreSQL, and MySQL" do
      messages = [
        "SQLite3::SQLException: no such table: cache_entries",
        'PG::UndefinedTable: ERROR: relation "cache_entries" does not exist',
        "Mysql2::Error: Table 'app_dev.cache_entries' doesn't exist"
      ]

      messages.each do |msg|
        diagnostic = described_class.new(StandardError.new(msg))
        expect(diagnostic.applies?).to be(true)
        expect(diagnostic.title).to eq("mankai-cache table is missing")
        expect(diagnostic.explanation).to include("cache_entries")
        expect(diagnostic.fix[:text]).to include("Mankai::Cache::SQL::Migration.install")
      end
    end

    it "ignores unrelated missing tables" do
      diagnostic = described_class.new(StandardError.new("no such table: users"))
      expect(diagnostic.applies?).to be(false)
    end

    it "checks exception causes" do
      cause = StandardError.new("no such table: app_cache_entries")
      wrapper = begin
        begin
          raise cause
        rescue StandardError
          raise StandardError, "query failed"
        end
      rescue StandardError => exception
        exception
      end

      expect(described_class.new(wrapper).applies?).to be(true)
    end

    it "registers with Hanami::Diagnostics when hanami_diagnostics.rb is loaded" do
      registrations = []
      fake_diagnostics = Module.new
      fake_diagnostics.define_singleton_method(:register) { |err, klass| registrations << [err, klass] }
      fake_hanami = Module.new
      fake_hanami.const_set(:Diagnostics, fake_diagnostics)
      stub_const("Hanami", fake_hanami)

      load File.expand_path("../../../../../lib/mankai/cache/sql/hanami_diagnostics.rb", __dir__)

      expect(registrations).to eq([["Sequel::DatabaseError", "Mankai::Cache::SQL::Diagnostics::MissingTables"]])
    end

    it "handles invalid UTF-8, binary, and UTF-16BE exception messages without raising" do
      bad_utf8 = "SQLite3::SQLException: \xFF no such table: cache_entries".dup.force_encoding("UTF-8")
      utf16 = "no such table: cache_entries".encode("UTF-16BE")
      binary = "no such table: cache_entries \xFF".b

      [bad_utf8, utf16, binary].each do |msg|
        diagnostic = described_class.new(StandardError.new(msg))
        expect(diagnostic.applies?).to be(true)
      end
    end
  end
end
