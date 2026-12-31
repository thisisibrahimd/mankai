# frozen_string_literal: true

module Mankai
  module Jobs
    # Turns a stored job key back into a job object.
    #
    # This is the only place a string from storage becomes code, so it is deliberately strict:
    # the key must sit under the jobs namespace, exist in the container, and resolve to a job
    # (an object whose class includes Performable). There is no constant lookup.
    #
    # @api private
    # @since 0.1.0
    module Registry
      # Resolves jobs from one dry-system container (such as a Hanami app or slice).
      #
      # @api private
      # @since 0.1.0
      class Container
        # @api private
        # @since 0.1.0
        attr_reader :container, :namespace

        # @api private
        # @since 0.1.0
        def initialize(container, namespace: "jobs")
          @container = container
          @namespace = namespace
        end

        # @api private
        # @since 0.1.0
        def fetch(key)
          key = key.to_s
          unless key.start_with?("#{namespace}.")
            raise UnknownJobError, "#{key.inspect} is outside the #{namespace.inspect} namespace"
          end
          raise UnknownJobError, "#{key.inspect} is not registered" unless container.key?(key)

          Registry.ensure_job!(key, container[key])
        end

        # @api private
        # @since 0.1.0
        def key?(key)
          fetch(key)
          true
        rescue UnknownJobError
          false
        end
      end

      # Resolves jobs across a Hanami app and its slices. Keys name the slice before a colon:
      #
      #   "jobs.send_welcome"     the app's job
      #   "admin:jobs.import"     the admin slice's job
      #
      # @api private
      # @since 0.1.0
      class Slices
        # @api private
        # @since 0.1.0
        KEY = /\A(?:(?<slice>[a-z0-9_]+):)?(?<key>.+)\z/

        # @api private
        # @since 0.1.0
        def initialize(app, namespace: "jobs")
          @app = app
          @namespace = namespace
        end

        # @api private
        # @since 0.1.0
        def fetch(key)
          match = KEY.match(key.to_s) or raise UnknownJobError, "#{key.inspect} is not a job key"
          Container.new(slice(match[:slice]), namespace: @namespace).fetch(match[:key])
        end

        # @api private
        # @since 0.1.0
        def key?(key)
          fetch(key)
          true
        rescue UnknownJobError
          false
        end

        private

        # @api private
        # @since 0.1.0
        def slice(name)
          return @app unless name

          @app.slices[name.to_sym]
        rescue StandardError => exception
          raise UnknownJobError, "no slice #{name.inspect} for this job (#{exception.class}: #{exception.message})"
        end
      end

      # Resolves jobs from an explicit Hash of key => job. Useful outside Hanami and in tests.
      #
      # @api private
      # @since 0.1.0
      class Map
        # @api private
        # @since 0.1.0
        def initialize(jobs)
          @jobs = jobs.transform_keys(&:to_s).freeze
        end

        # @api private
        # @since 0.1.0
        def fetch(key)
          job = @jobs.fetch(key.to_s) { raise UnknownJobError, "#{key.to_s.inspect} is not registered" }
          Registry.ensure_job!(key, job)
        end

        # @api private
        # @since 0.1.0
        def key?(key)
          @jobs.key?(key.to_s)
        end
      end

      # @api private
      # @since 0.1.0
      def self.ensure_job!(key, object)
        return object if object.class.include?(Performable)

        raise UnknownJobError, "#{key.to_s.inspect} resolves to a #{object.class}, not a job (include Mankai::Jobs::Performable)"
      end
    end
  end
end
