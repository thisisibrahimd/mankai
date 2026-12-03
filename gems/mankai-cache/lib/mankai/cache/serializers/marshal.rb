# frozen_string_literal: true

module Mankai
  class Cache
    module Serializers
      # @api public
      # @since 0.1.0
      module Marshal
        module_function

        # @api public
        # @since 0.1.0
        def dump(value)
          ::Marshal.dump(value)
        end

        # @api public
        # @since 0.1.0
        def load(data)
          ::Marshal.load(data) # rubocop:disable Security/MarshalLoad
        end
      end
    end
  end
end
