# frozen_string_literal: true

module DemoApp
  class Settings < Hanami::Settings
    # rack-session needs at least 64 bytes.
    setting :session_secret, constructor: Types::String.constrained(min_size: 64)
    # Signs short-lived socket tokens; mankai-sockets needs at least 32 bytes.
    setting :sockets_token_secret, constructor: Types::String.constrained(min_size: 32)
  end
end
