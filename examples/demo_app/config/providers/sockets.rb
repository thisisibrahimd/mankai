# frozen_string_literal: true

require "mankai/sockets"
require "mankai/sockets/sql"

# Registers "sockets.endpoint", "sockets.server", "sockets.broadcaster", "sockets.backend",
# "sockets.channels" and, because token_secret is set, "sockets.tokens".
Hanami.app.register_provider(:sockets, namespace: true, from: :mankai_sockets, source: :sockets) do
  configure do |config|
    config.backend =
      if Hanami.env?(:test)
        :memory
      else
        Mankai::Sockets::SQL.backend(gateway: "db.gateway")
      end

    # The browser fetches a token from /chat/token (actions/chat/token.rb) before each connect.
    # A verified token's subject arrives as a String; without a token, fall back to the session.
    config.token_secret = Hanami.app.settings.sockets_token_secret
    config.authenticator = lambda do |request, token_subject|
      user_id = token_subject || request.session[:user_id]
      user_id && Mankai::Sockets::Identity.new(key: "user:#{user_id}", value: user_id)
    end
    config.allowed_origins = :same_origin
    config.channels = {"chat" => "channels.chat"}
  end
end
