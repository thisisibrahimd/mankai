# frozen_string_literal: true

module Admin
  module Repos
    class GreetingRepo < Admin::DB::Repo
      def create(attrs) = greetings.changeset(:create, attrs).commit

      def all = greetings.to_a
    end
  end
end
