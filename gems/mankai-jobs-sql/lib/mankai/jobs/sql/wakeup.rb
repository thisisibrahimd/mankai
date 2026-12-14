# frozen_string_literal: true

module Mankai
  module Jobs
    module SQL
      # Wakes idle workers when jobs become ready, so they don't wait for their next poll.
      #
      # @api private
      # @since 0.2.0
      module Wakeup
        # The parts of a backend's wake-up mechanism. The store signals them when jobs become
        # ready.
        #
        # @api private
        # @since 0.2.0
        class Mechanism
          # @param parts [Array<#signal>]
          #
          # @api private
          # @since 0.2.0
          def initialize(parts = [])
            @parts = parts.freeze
          end

          # Called inside the transaction that made jobs ready on `db`.
          #
          # @param queues [Array<String>] sorted, distinct queue names
          #
          # @api private
          # @since 0.2.0
          def signal(db, queues)
            @parts.each { |part| part.signal(db, queues) }
          end
        end

        # Wakes nobody: workers find jobs by polling.
        #
        # @api private
        # @since 0.2.0
        NONE = Mechanism.new
      end
    end
  end
end
