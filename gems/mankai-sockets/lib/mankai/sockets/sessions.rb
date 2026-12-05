# frozen_string_literal: true

module Mankai
  module Sockets
    # The sessions in this process, indexed by id and searchable by identity key. One mutex
    # guards the whole table.
    #
    # @api private
    # @since 0.1.0
    class Sessions
      # @api private
      # @since 0.1.0
      def initialize
        @items = {}
        @mutex = Mutex.new
      end

      # @api private
      # @since 0.1.0
      def add(session)
        @mutex.synchronize { @items[session.id] = session }
      end

      # @api private
      # @since 0.1.0
      def remove(session)
        @mutex.synchronize { @items.delete(session.id) }
      end

      # @api private
      # @since 0.1.0
      def each(&block)
        @mutex.synchronize { @items.values.dup }.each(&block)
      end

      # @api private
      # @since 0.1.0
      def for_identity(key)
        @mutex.synchronize { @items.values.select { |session| session.identity_key == key } }
      end

      # @api private
      # @since 0.1.0
      def count_for_identity(key)
        for_identity(key).size
      end
    end
  end
end
