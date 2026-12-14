# frozen_string_literal: true

RSpec.describe Mankai::Jobs::SQL::QueuePatterns do
  {
    ["default", "default"] => true,
    ["default", "defaults"] => false,
    ["low*", "low"] => true,
    ["low*", "low_priority"] => true,
    ["low*", "below"] => false,
    ["*", "anything"] => true
  }.each do |(pattern, queue), expected|
    it "#{expected ? "matches" : "doesn't match"} #{queue.inspect} with #{pattern.inspect}" do
      expect(described_class.match?(pattern, queue)).to be(expected)
    end
  end

  it "matches any queue when a worker lists any matching pattern, or none" do
    expect(described_class.any?(%w[reports mail*], "mailers")).to be(true)
    expect(described_class.any?(%w[reports], "mailers")).to be(false)
    expect(described_class.any?([], "mailers")).to be(true)
  end
end
