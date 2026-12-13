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
        @identity_keys = {}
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
        @mutex.synchronize do
          @identity_keys.delete(session.id)
          @items.delete(session.id)
        end
      end

      # Ties the session to an identity, unless the identity already has max sessions. Counting
      # and recording happen under one lock, so concurrent hellos can't both take the last place.
      #
      # @return [Boolean] whether the session got a place
      #
      # @api private
      # @since 0.1.0
      def claim(session, key, max)
        @mutex.synchronize do
          taken = @identity_keys.count { |id, other| other == key && id != session.id }
          next false if taken >= max

          @items[session.id] = session
          @identity_keys[session.id] = key
          true
        end
      end

      # @api private
      # @since 0.1.0
      def each(&block)
        @mutex.synchronize { @items.values.dup }.each(&block)
      end

      # @api private
      # @since 0.1.0
      def for_identity(key)
        @mutex.synchronize { @identity_keys.filter_map { |id, other| @items[id] if other == key } }
      end

      # @api private
      # @since 0.1.0
      def count_for_identity(key)
        for_identity(key).size
      end
    end
  end
end
