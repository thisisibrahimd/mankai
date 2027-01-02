# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::Diagnostics do
  describe Mankai::Jobs::SQL::Diagnostics::MissingTables do
    def diagnostic(message, cause: nil)
      error =
        begin
          begin
            raise cause if cause
          rescue StandardError => exception
            raise Sequel::DatabaseError, message, cause: exception
          end
          raise Sequel::DatabaseError, message
        rescue Sequel::DatabaseError => exception
          exception
        end
      described_class.new(error, nil)
    end

    it "recognises missing job tables on each database" do
      expect(diagnostic("SQLite3::SQLException: no such table: jobs_ready")).to be_applies
      expect(diagnostic(%(PG::UndefinedTable: ERROR:  relation "jobs_records" does not exist))).to be_applies
      expect(diagnostic("Mysql2::Error: Table 'app.jobs_claimed' doesn't exist")).to be_applies
      expect(diagnostic("wrapped", cause: RuntimeError.new("no such table: myapp_jobs_ready"))).to be_applies
    end

    it "ignores other tables and errors" do
      expect(diagnostic("no such table: users")).not_to be_applies
      expect(diagnostic("syntax error")).not_to be_applies
    end

    it "explains and offers a fix" do
      d = diagnostic("no such table: jobs_ready")

      expect(d.title).to eq("mankai-jobs tables are missing")
      expect(d.explanation).to include("`jobs_ready`")
      expect(d.fix).to include(name: "Install and run the migration")
    end

    it "registers itself through the gem's diagnostics file" do
      registered = []
      stub_const("Hanami::Diagnostics", Module.new.tap { |m|
        m.define_singleton_method(:register) { |*args|
          registered << args
        }
      })
      spec = Gem::Specification.load(SPEC_ROOT.join("..", "mankai-jobs-sql.gemspec").to_s)

      load SPEC_ROOT.join("..", spec.metadata.fetch("hanami_diagnostics")).to_s
      expect(registered).to eq([["Sequel::DatabaseError", described_class.name]])
    end

    it "raises Mankai::Jobs::Error when a fix command fails" do
      d = diagnostic("no such table: jobs_ready")
      allow(d).to receive(:`).and_return("boom")
      system("false")

      expect { d.run_fix }.to raise_error(Mankai::Jobs::Error, /failed:\nboom/)
    end
  end
end
