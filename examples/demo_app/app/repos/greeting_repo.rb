# frozen_string_literal: true

module DemoApp
  module Repos
    class GreetingRepo < DemoApp::DB::Repo
      def create(attrs) = greetings.changeset(:create, attrs).commit

      def all = greetings.to_a
    end
  end
end
