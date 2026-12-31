# frozen_string_literal: true

require "tmpdir"

RSpec.describe Mankai::Jobs::SQL::Migration do
  describe "identifier validation" do
    it "rejects unsafe table_prefix values in Tables, Options, render, install, and apply" do
      bad_prefixes = ["jobs_; DROP TABLE users;--", "123_jobs_", "Jobs_", "jobs-bad_", ""]
      bad_prefixes.each do |bad|
        expect { Mankai::Jobs::SQL::Tables.new(bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { Mankai::Jobs::SQL::Options.call(table_prefix: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.render(table_prefix: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        expect { described_class.apply(DB, table_prefix: bad) }.to raise_error(Mankai::Jobs::ConfigurationError)
        Dir.mktmpdir do |root|
          expect { described_class.install(root: root, out: StringIO.new, table_prefix: bad) }
            .to raise_error(Mankai::Jobs::ConfigurationError)
        end
      end
    end

    it "rejects unknown migration_dsl values in render" do
      expect { described_class.render(migration_dsl: "Kernel.system('id'); Sequel") }
        .to raise_error(Mankai::Jobs::ConfigurationError, /migration_dsl/)
    end
  end
end
