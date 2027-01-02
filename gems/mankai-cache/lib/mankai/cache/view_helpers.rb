# frozen_string_literal: true

module Mankai
  class Cache
    # A template helper that caches part of a page.
    #
    #   # app/views/helpers.rb
    #   module Bookshelf
    #     module Views
    #       module Helpers
    #         include Mankai::Cache::ViewHelpers
    #       end
    #     end
    #   end
    #
    #   # app/views/context.rb: the helper reads the cache from the view context
    #   class Context < Hanami::View::Context
    #     include Deps["cache"]
    #   end
    #
    #   <%= cache ["books", book.id, book.updated_at] do %>
    #     <%= render "books/card", book: book %>
    #   <% end %>
    #
    # The key must change whenever the cached HTML should: include the records it shows and
    # their update times (a record can be a key part itself only if it has `cache_key`, and
    # then `cache_version` versions it), and anything else the HTML
    # depends on, such as the locale or the current user's role. Changing the template does not
    # change the key, so add a version to it, e.g. `cache ["v2", book]`, when you change markup.
    #
    # Keys are stored under "views/", apart from your own keys.
    #
    # @api public
    # @since 0.1.0
    module ViewHelpers
      # @param key [Object] see Key.expand
      # @param options see Cache#fetch (expires_in:, version:, race_condition_ttl:, ...)
      # @return [String] the HTML, marked safe
      #
      # @api public
      # @since 0.1.0
      # :reek:ManualDispatch
      def cache(key, **options)
        unless _context.respond_to?(:cache)
          raise ConfigurationError, "the cache helper needs the view context to have the cache: add " \
            "include Deps[\"cache\"] to your view context class"
        end

        # A plain String, so the cached copy does not depend on the view library's string class.
        html = _context.cache.fetch(["views", key], **options) { String.new(yield.to_s) }
        html.html_safe
      end
    end
  end
end
