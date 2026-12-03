# frozen_string_literal: true

require "mankai/cache"

# Registers "cache". Development keeps entries in tmp/cache, so they survive code reloads; tests
# use memory, so each run starts empty.
Hanami.app.register_provider(:cache, from: :mankai_cache) do
  configure do |config|
    config.store = Hanami.env?(:test) ? :memory : :file
    config.expires_in = 3600
  end
end
