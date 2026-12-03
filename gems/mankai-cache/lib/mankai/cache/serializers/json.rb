# frozen_string_literal: true

require "json"

module Mankai
  class Cache
    module Serializers
      # @api public
      # @since 0.1.0
      module JSON
        module_function

        # @api public
        # @since 0.1.0
        def dump(value)
          ::JSON.generate(value)
        end

        # @api public
        # @since 0.1.0
        def load(data)
          ::JSON.parse(data.dup.force_encoding(Encoding::UTF_8))
        end
      end
    end
  end
end
