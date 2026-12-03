# frozen_string_literal: true

module DemoApp
  module Mailers
    class Welcome < DemoApp::Mailer
      from "hello@demo.test"
      to { |email:| email }
      subject { |name:| "Welcome, #{name}!" }

      expose :name
    end
  end
end
