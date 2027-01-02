# frozen_string_literal: true

require "fileutils"
require "tmpdir"
require_relative "../../spec_helper"

RSpec.describe Mankai::Quality::ReekChecker do
  subject(:checker) { described_class.new(tmpdir, paths: %w[gems]) }

  let(:tmpdir) { Dir.mktmpdir }

  after { FileUtils.remove_entry(tmpdir) }

  def write_file(rel, content)
    path = File.join(tmpdir, rel)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  it "detects smells in scanned files with repo-relative paths" do
    write_file("gems/sample/lib/sample.rb", "class Sample; def check(x); x.nil?; end; end\n")

    expect(checker.call.map(&:smell_type)).to include("NilCheck", "IrresponsibleModule")
  end

  it "respects exclude_paths from .reek.yml" do
    write_file(".reek.yml", "exclude_paths:\n  - gems/sample/spec\n")
    write_file("gems/sample/spec/sample_spec.rb", "class Sample; def check(x); x.nil?; end; end\n")

    expect(checker.call).to be_empty
  end
end
