# auto_register: false
# frozen_string_literal: true

require "mankai/sockets"

module DemoApp
  # Base class for this app's channels (app/channels/), like app/action.rb is for actions.
  class Channel < Mankai::Sockets::Channel
  end
end
