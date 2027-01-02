# frozen_string_literal: true

RSpec.describe Mankai::Sockets::SQL::Diagnostics do
  describe Mankai::Sockets::SQL::Diagnostics::MissingTables do
    it "applies to missing mankai-sockets tables across SQLite, PostgreSQL, and MySQL" do
      messages = [
        "SQLite3::SQLException: no such table: sockets_messages",
        'PG::UndefinedTable: ERROR: relation "sockets_messages" does not exist',
        "Mysql2::Error: Table 'app_dev.sockets_messages' doesn't exist"
      ]

      messages.each do |msg|
        diagnostic = described_class.new(StandardError.new(msg))
        expect(diagnostic.applies?).to be(true)
        expect(diagnostic.title).to eq("mankai-sockets tables are missing")
        expect(diagnostic.explanation).to include("sockets_messages")
        expect(diagnostic.fix[:text]).to include("hanami sockets install")
      end
    end

    it "ignores unrelated missing tables" do
      diagnostic = described_class.new(StandardError.new("no such table: users"))
      expect(diagnostic.applies?).to be(false)
    end

    it "checks exception causes" do
      cause = StandardError.new("no such table: app_sockets_messages")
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

      load File.expand_path("../../../../../lib/mankai/sockets/sql/hanami_diagnostics.rb", __dir__)

      expect(registrations).to eq([["Sequel::DatabaseError", "Mankai::Sockets::SQL::Diagnostics::MissingTables"]])
    end
  end
end
