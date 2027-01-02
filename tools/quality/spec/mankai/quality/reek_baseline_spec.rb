# frozen_string_literal: true

require "tmpdir"
require_relative "../../spec_helper"

RSpec.describe Mankai::Quality::ReekBaseline do
  subject(:baseline) { described_class.new(baseline_path) }

  let(:tmpdir) { Dir.mktmpdir }
  let(:baseline_path) { File.join(tmpdir, "reek_baseline.yml") }
  let(:first_warning) do
    Mankai::Quality::Warning.new(
      id: "a.rb:Foo#bar:FeatureEnvy:refers to 'x' more than self",
      source: "a.rb",
      context: "Foo#bar",
      smell_type: "FeatureEnvy",
      message: "refers to 'x' more than self",
      lines: [10]
    )
  end
  let(:second_warning) do
    Mankai::Quality::Warning.new(
      id: "b.rb:Bar#baz:NilCheck:performs a nil-check",
      source: "b.rb",
      context: "Bar#baz",
      smell_type: "NilCheck",
      message: "performs a nil-check",
      lines: [4]
    )
  end

  after { FileUtils.remove_entry(tmpdir) }

  describe "#evaluate" do
    before { baseline.write([first_warning]) }

    it "passes when current warnings match the baseline" do
      expect(baseline.evaluate([first_warning])).to be_ok
    end

    it "counts baselined warnings" do
      expect(baseline.evaluate([first_warning]).baselined_count).to eq(1)
    end

    it "fails when a new warning appears" do
      expect(baseline.evaluate([first_warning, second_warning]).new_warnings).to eq([second_warning])
    end

    it "fails when an existing warning ID increases in count" do
      result = baseline.evaluate([first_warning, first_warning])
      expect(result.new_warnings).to eq([first_warning])
    end

    it "fails when a baselined warning has been fixed" do
      stale = described_class::StaleEntry.new(id: first_warning.id, expected_count: 1, actual_count: 0)
      expect(baseline.evaluate([]).stale_entries).to eq([stale])
    end
  end

  describe "Evaluation.strict" do
    it "reports all warnings as open regardless of baseline" do
      expect(described_class::Evaluation.strict([first_warning]).new_warnings).to eq([first_warning])
    end
  end
end
