# frozen_string_literal: true

require "hanami"
require "rack/static"

module DemoApp
  class App < Hanami::App
    # Sockets authenticate from the session, so the upgrade request needs the session middleware.
    config.actions.sessions = :cookie, {secret: settings.session_secret}

    # The demo has no hanami-assets, so serve the browser scripts in public/js directly.
    config.middleware.use Rack::Static, urls: ["/js"], root: File.expand_path("../public", __dir__)
  end
end
