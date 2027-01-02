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

      # Resolves reserved `mankai.*` job keys mapped to container keys, delegating all other keys
      # to the wrapped app or slice registry.
      #
      # Stores only frozen string container keys and resolves each component fresh from the
      # container on every call, so library jobs can depend on providers that start later and
      # honour `Hanami.app.reload`.
      #
      # @api private
      # @since 0.3.0
      class Library
        # Reserved prefix for library-provided job keys.
        #
        # @api private
        # @since 0.3.0
        PREFIX = "mankai."

        # Validates a `library_jobs` map and returns a frozen copy without mutating the caller's hash.
        #
        # @param map [Object] expected Hash mapping `mankai.*` String job keys to String container keys
        # @return [Hash{String => String}] frozen copy
        # @raise [ConfigurationError] when `map` or any entry is invalid
        #
        # @api private
        # @since 0.3.0
        def self.normalize_map!(map)
          unless map.is_a?(Hash)
            raise ConfigurationError, "library_jobs must be a Hash of String => String, got #{map.class}"
          end

          map.each_with_object({}) do |(job_key, container_key), copy|
            validate_entry!(job_key, container_key)
            copy[job_key.dup.freeze] = container_key.dup.freeze
          end.freeze
        end

        # Validates one `library_jobs` entry.
        #
        # @api private
        # @since 0.3.0
        def self.validate_entry!(job_key, container_key)
          unless job_key.is_a?(String) && !job_key.empty?
            raise ConfigurationError,
              "library_jobs keys must be non-empty Strings starting with #{PREFIX.inspect}, got #{job_key.inspect}"
          end
          unless job_key.start_with?(PREFIX) && job_key.length > PREFIX.length
            raise ConfigurationError,
              "library_jobs key #{job_key.inspect} must start with the reserved #{PREFIX.inspect} prefix " \
              "followed by a job name"
          end
          return if container_key.is_a?(String) && !container_key.empty?

          raise ConfigurationError,
            "library_jobs value for #{job_key.inspect} must be a non-empty String container key, " \
            "got #{container_key.inspect}"
        end
        private_class_method :validate_entry!

        # @param inner [#fetch, #key?] wrapped app or slice registry
        # @param container [#key?, #[]] primary container (app or slice)
        # @param map [Hash{String => String}] reserved `mankai.*` job keys mapped to container keys
        # @param fallback_container [#key?, #[], nil] app container checked when `container` is a slice
        #
        # @api private
        # @since 0.3.0
        def initialize(inner:, container:, map: {}, fallback_container: nil)
          @inner = inner
          @container = container
          @fallback_container = fallback_container
          @map = self.class.normalize_map!(map)
        end

        # @api private
        # @since 0.3.0
        def fetch(key)
          key = key.to_s
          return @inner.fetch(key) unless key.start_with?(PREFIX)

          container_key = @map.fetch(key) do
            raise UnknownJobError, "#{key.inspect} is not mapped in library_jobs"
          end
          Registry.ensure_job!(key, resolve(key, container_key))
        end

        # @api private
        # @since 0.3.0
        def key?(key)
          fetch(key)
          true
        rescue UnknownJobError
          false
        end

        private

        # Resolves `container_key` freshly from the primary container, falling back to the app
        # container when registered in a slice.
        #
        # @api private
        # @since 0.3.0
        def resolve(job_key, container_key)
          return @container[container_key] if @container.key?(container_key)
          if @fallback_container && !@fallback_container.equal?(@container) && @fallback_container.key?(container_key)
            return @fallback_container[container_key]
          end

          raise UnknownJobError, "#{job_key.inspect} (mapped to #{container_key.inspect}) is not registered"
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
