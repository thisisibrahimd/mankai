# auto_register: false
# frozen_string_literal: true

require "mankai/jobs"

module DemoApp
  # Base class for this app's jobs (app/jobs/), like app/action.rb is for actions.
  class Job < Mankai::Jobs::Job
  end
end
