# frozen_string_literal: true

module DemoApp
  module Relations
    class Greetings < DemoApp::DB::Relation
      schema :greetings, infer: true
    end
  end
end
