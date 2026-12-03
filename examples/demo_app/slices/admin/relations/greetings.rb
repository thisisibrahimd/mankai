# frozen_string_literal: true

module Admin
  module Relations
    class Greetings < Admin::DB::Relation
      schema :greetings, infer: true
    end
  end
end
