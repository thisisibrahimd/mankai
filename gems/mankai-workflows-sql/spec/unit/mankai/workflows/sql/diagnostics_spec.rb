# frozen_string_literal: true

RSpec.describe Mankai::Workflows::SQL::Diagnostics do
  describe Mankai::Workflows::SQL::Diagnostics::MissingTables do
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

    it "recognises missing workflow tables on each database" do
      expect(diagnostic("SQLite3::SQLException: no such table: workflow_runs")).to be_applies
      expect(diagnostic(%(PG::UndefinedTable: ERROR:  relation "workflow_events" does not exist))).to be_applies
      expect(diagnostic("Mysql2::Error: Table 'app.workflow_open_runs' doesn't exist")).to be_applies
      expect(diagnostic("wrapped", cause: RuntimeError.new("no such table: myapp_workflow_timers"))).to be_applies
    end

    it "ignores other tables and errors" do
      expect(diagnostic("no such table: users")).not_to be_applies
      expect(diagnostic("syntax error")).not_to be_applies
    end

    it "explains and offers a fix" do
      d = diagnostic("no such table: workflow_runs")

      expect(d.title).to eq("mankai-workflows tables are missing")
      expect(d.explanation).to include("`workflow_runs`")
      expect(d.fix).to include(name: "Install and run the migration")
    end

    it "registers itself through the gem's diagnostics file" do
      registered = []
      stub_const("Hanami::Diagnostics", Module.new.tap { |m|
        m.define_singleton_method(:register) { |*args|
          registered << args
        }
      })
      spec = Gem::Specification.load(SPEC_ROOT.join("..", "mankai-workflows-sql.gemspec").to_s)

      load SPEC_ROOT.join("..", spec.metadata.fetch("hanami_diagnostics")).to_s
      expect(registered).to eq([["Sequel::DatabaseError", described_class.name]])
    end

    it "raises Mankai::Workflows::Error when a fix command fails" do
      d = diagnostic("no such table: workflow_runs")
      allow(d).to receive(:`).and_return("boom")
      system("false")

      expect { d.run_fix }.to raise_error(Mankai::Workflows::Error, /failed:\nboom/)
    end

    it "diagnoses missing Phase 2 tables and columns and suggests install --upgrade" do
      [
        "SQLite3::SQLException: no such table: workflow_updates",
        %(PG::UndefinedTable: ERROR:  relation "workflow_search" does not exist),
        "SQLite3::SQLException: no such column: token_digest:\nSELECT * FROM `workflow_activities`",
        %(PG::UndefinedColumn: ERROR:  column "suspended" does not exist\nLINE 1: SELECT "suspended" FROM "workflow_open_runs"),
        "Mysql2::Error: Unknown column 'workflow_runs.memo' in 'field list'"
      ].each do |message|
        d = diagnostic(message)
        expect(d).to be_applies
        expect(d.title).to include("Phase 2")
        expect(d.fix[:text]).to include("hanami workflows install --upgrade")
        expect(d.fix[:text]).to include("hanami db migrate")
      end
    end

    it "does not match missing Phase 2 column names on unrelated application tables" do
      expect(diagnostic("SQLite3::SQLException: no such column: users.suspended")).not_to be_applies
      expect(
        diagnostic(%(PG::UndefinedColumn: ERROR:  column "memo" does not exist\nLINE 1: SELECT "memo" FROM "invoices"))
      ).not_to be_applies
      expect(diagnostic("Mysql2::Error: Unknown column 'orders.memo' in 'field list'")).not_to be_applies
    end
  end
end
