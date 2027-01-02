# frozen_string_literal: true

require "digest"
require "dry/system"
require "zeitwerk"

module Mankai
  # Caching for Hanami apps. See README.md.
  #
  # A cache turns keys into strings, encodes values with their expiry and version, and keeps them
  # in a store. Inject it as the "cache" component (see ProviderSource), or build one directly:
  #
  #   cache = Mankai::Cache.new(store: Mankai::Cache::Stores::Memory.new, expires_in: 300)
  #   cache.fetch(["book", id]) { book_repo.find(id).to_h }
  #
  # @api public
  # @since 0.1.0
  class Cache
    # Longer keys are shortened and given a digest suffix, so every store can hold them.
    #
    # @api public
    # @since 0.1.0
    DEFAULT_MAX_KEY_SIZE = 250

    # The shortest max_key_size: a shortened key keeps at least its ":sha256:<digest>" suffix.
    #
    # @api public
    # @since 0.1.0
    MIN_MAX_KEY_SIZE = 72

    # @api private
    # @since 0.1.0
    def self.gem_loader
      @gem_loader ||= Zeitwerk::Loader.new.tap do |loader|
        root = File.expand_path("..", __dir__)
        loader.tag = "mankai-cache"
        loader.inflector = Zeitwerk::GemInflector.new("#{root}/mankai-cache.rb")
        loader.push_dir(root)
        loader.ignore(
          "#{root}/mankai-cache.rb",
          "#{root}/mankai/cache/{errors,version}.rb",
          # Required by test suites.
          "#{root}/mankai/cache/testing"
        )
        loader.inflector.inflect("json" => "JSON")
      end
    end

    gem_loader.setup
    require_relative "cache/errors"
    require_relative "cache/version"

    Dry::System.register_provider_source(:cache, group: :mankai_cache, source: ProviderSource)

    # @api public
    # @since 0.1.0
    attr_reader :store, :namespace, :expires_in, :coder, :max_key_size, :clock, :instrumenter

    # @param store [#read, #write, #delete, #update, #clear, #cleanup] where entries are kept
    #   (see Store)
    # @param namespace [String, nil] prefixed to every key, e.g. to share a store between apps
    # @param expires_in [Numeric, nil] default lifetime of written entries, in seconds; nil keeps
    #   them until the store evicts them
    # @param coder [Coder] encodes entries (serializer and compression)
    # @param clock [#call] returns the current Time
    # @param instrumenter [Instrumenter]
    #
    # @api public
    # @since 0.1.0
    def initialize(
      store: Stores::Memory.new,
      namespace: nil,
      expires_in: nil,
      coder: Coder.new,
      max_key_size: DEFAULT_MAX_KEY_SIZE,
      clock: -> { Time.now },
      instrumenter: Instrumenter::NULL
    )
      unless max_key_size.is_a?(Integer) && max_key_size >= MIN_MAX_KEY_SIZE
        raise ConfigurationError, "max_key_size must be an Integer of at least #{MIN_MAX_KEY_SIZE}, got " \
          "#{max_key_size.inspect}"
      end
      validate_numeric!(expires_in, name: "expires_in", error_class: ConfigurationError)

      @store = store
      @namespace = namespace&.to_s
      @expires_in = expires_in
      @coder = coder
      @max_key_size = max_key_size
      @clock = clock
      @instrumenter = instrumenter
    end

    # @param key [Object] see Key.expand
    # @param version [#to_s, nil] the entry is a miss unless written with this version (compared
    #   as a String, so 3 and "3" match); taken from the key's `cache_version` when not given
    # @return [Object, nil] the value, or nil on a miss
    #
    # @api public
    # @since 0.1.0
    def read(key, version: nil)
      name = key_for(key)
      instrument(:read, key: name) do |payload|
        entry = read_entry(name)
        payload[:hit] = usable?(entry, version_for(key, version))
        payload[:hit] ? entry.value : nil
      end
    end

    # @return [Hash{Object => Object}] the values found, by the keys given (misses are left out)
    #
    # @api public
    # @since 0.1.0
    def read_multi(*keys, version: nil)
      unique_keys = keys.uniq
      key_to_name = unique_keys.to_h { |key| [key, key_for(key)] }
      store_names = key_to_name.values.uniq
      instrument(:read_multi, keys: store_names) do |payload|
        decoded = decode_multi(store_names)
        current_time = now
        found = {}
        hits = [] if instrumenter.notifications
        key_to_name.each do |key, name|
          entry = decoded[name]
          next unless usable?(entry, version_for(key, version), at: current_time)

          found[key] = entry.value
          hits << name if hits
        end
        payload[:hits] = hits.uniq if hits
        found
      end
    end

    # @param expires_in [Numeric, nil] seconds until the entry expires
    # @param expires_at [Time, Numeric, nil] when the entry expires (instead of expires_in)
    # @param version [String, nil] see #read
    # @return [true]
    #
    # @api public
    # @since 0.1.0
    def write(key, value, expires_in: self.expires_in, expires_at: nil, version: nil)
      name = key_for(key)
      instrument(:write, key: name) do
        expires_at = expiry(expires_in, expires_at)
        entry = Entry.new(value: value, expires_at: expires_at, version: version_for(key, version))
        store.write(name, coder.dump(entry), expires_at: entry.expires_at)
        true
      end
    end

    # @param values [Hash{Object => Object}]
    # @param expires_in [Numeric, nil] seconds until the entries expire
    # @param expires_at [Time, Numeric, nil] when the entries expire (instead of expires_in)
    # @param version [String, nil] see #read
    # @return [true]
    #
    # @api public
    # @since 0.1.0
    def write_multi(values, expires_in: self.expires_in, expires_at: nil, version: nil)
      expires_at = expiry(expires_in, expires_at)
      entries = values.to_h do |key, value|
        entry = Entry.new(value: value, expires_at: expires_at, version: version_for(key, version))
        [key_for(key), coder.dump(entry)]
      end
      instrument(:write_multi, keys: entries.keys) do
        store.write_multi(entries, expires_at: expires_at)
        true
      end
    end

    # Returns the cached value, or runs the block, stores its result and returns it.
    #
    # @param force [Boolean] run the block even on a hit
    # @param skip_nil [Boolean] do not store a nil result
    # @param race_condition_ttl [Numeric, nil] when the entry has expired, keep serving it to
    #   other callers for this many seconds while this one runs the block, so that a popular
    #   key's value is recomputed once rather than by every caller at the same time
    # @param expires_in [Numeric, nil] seconds until the entry expires
    # @param expires_at [Time, Numeric, nil] when the entry expires (instead of expires_in)
    # @param version [String, nil] see #read
    # @yieldparam key [Object] the key given
    #
    # @api public
    # @since 0.1.0
    def fetch(
      key,
      force: false,
      skip_nil: false,
      race_condition_ttl: nil,
      expires_in: self.expires_in,
      expires_at: nil,
      version: nil
    )
      raise ArgumentError, "fetch needs a block to compute missing values" unless block_given?

      race_ttl = validate_numeric!(race_condition_ttl, name: "race_condition_ttl")
      add_duration!(race_ttl, name: "race_condition_ttl") unless race_ttl.nil?
      expiry(expires_in, expires_at)
      name = key_for(key)
      resolved_version = version_for(key, version)
      instrument(:fetch, key: name) do |payload|
        entry = force ? nil : read_entry(name)
        payload[:hit] = usable?(entry, resolved_version)
        if payload[:hit]
          entry.value
        else
          fetch_miss(key, name, entry, resolved_version, race_ttl, skip_nil: skip_nil,
            expires_in: expires_in, expires_at: expires_at, version: version) { yield(key) }
        end
      end
    end

    # Like #fetch, for several keys: the block runs once for each missing key.
    #
    # @param skip_nil [Boolean] do not store nil results
    # @param expires_in [Numeric, nil] seconds until the entries expire
    # @param expires_at [Time, Numeric, nil] when the entries expire (instead of expires_in)
    # @param version [String, nil] see #read
    # @return [Hash{Object => Object}] values by key, in the order given
    #
    # @api public
    # @since 0.1.0
    def fetch_multi(*keys, skip_nil: false, expires_in: self.expires_in, expires_at: nil, version: nil)
      raise ArgumentError, "fetch_multi needs a block to compute missing values" unless block_given?

      expiry(expires_in, expires_at)
      unique_keys = keys.uniq
      found = read_multi(*unique_keys, version: version)
      computed = {}
      unique_keys.each { |key| computed[key] = yield(key) unless found.key?(key) }
      to_write = skip_nil ? computed.compact : computed
      write_multi(to_write, expires_in: expires_in, expires_at: expires_at, version: version) if to_write.any?
      unique_keys.to_h { |key| [key, found.fetch(key) { computed[key] }] }
    end

    # @api public
    # @since 0.1.0
    def exist?(key, version: nil)
      name = key_for(key)
      instrument(:exist, key: name) do |payload|
        payload[:hit] = usable?(read_entry(name), version_for(key, version))
      end
    end

    # @return [Boolean] whether there was an entry
    #
    # @api public
    # @since 0.1.0
    def delete(key)
      name = key_for(key)
      instrument(:delete, key: name) { store.delete(name) }
    end

    # @return [Integer] how many entries were deleted
    #
    # @api public
    # @since 0.1.0
    def delete_multi(keys)
      names = keys.map { |key| key_for(key) }
      instrument(:delete_multi, keys: names) { store.delete_multi(names) }
    end

    # Adds to an Integer value atomically, starting from 0. The entry keeps its expiry, or gets
    # `expires_in` when it is new. Like #read, it uses the key's version: an entry written with
    # another version starts again from 0, and the new value is written with this version, so
    # #read finds it.
    #
    # @param amount [Integer]
    # @param version [#to_s, nil] see #read
    # @return [Integer] the new value
    # @raise [ArgumentError] if `amount` is not an Integer
    # @raise [InvalidValueError] if the existing cached value is not an Integer
    #
    # @api public
    # @since 0.1.0
    def increment(key, amount = 1, expires_in: self.expires_in, version: nil)
      validate_increment_amount!(amount)
      expiry(expires_in, nil)
      name = key_for(key)
      version = version_for(key, version)
      instrument(:increment, key: name, amount: amount) do
        value = nil
        store.update(name) do |data|
          entry = data && coder.load(data)
          entry = nil unless usable?(entry, version)
          current = counter_value(entry, name)
          value = current + amount
          expires_at = entry ? entry.expires_at : expiry(expires_in, nil)
          [coder.dump(Entry.new(value: value, expires_at: expires_at, version: version)), expires_at]
        end
        value
      end
    end

    # @param amount [Integer]
    # @param version [#to_s, nil] see #read
    # @return [Integer] the new value
    # @raise [ArgumentError] if `amount` is not an Integer
    # @raise [InvalidValueError] if the existing cached value is not an Integer
    #
    # @api public
    # @since 0.1.0
    def decrement(key, amount = 1, expires_in: self.expires_in, version: nil)
      validate_increment_amount!(amount)
      increment(key, -amount, expires_in: expires_in, version: version)
    end

    # Deletes every entry in the store, including other namespaces' entries.
    #
    # @api public
    # @since 0.1.0
    def clear
      instrument(:clear) { store.clear }
    end

    # Deletes expired entries, for stores that keep them until asked.
    #
    # @api public
    # @since 0.1.0
    def cleanup
      instrument(:cleanup) { store.cleanup(now) }
    end

    # Releases the store's resources (e.g. a background thread or a connection pool).
    #
    # @api public
    # @since 0.1.0
    def close
      store.close
    end

    # The string a key is stored under: expanded, namespaced, and shortened when too long.
    #
    # @api public
    # @since 0.1.0
    def key_for(key)
      name = Key.expand(key)
      name = "#{Key.normalize_string(namespace.to_s)}:#{name}" if namespace
      return name if name.bytesize <= max_key_size

      digest = Digest::SHA256.hexdigest(name)
      "#{name.byteslice(0, max_key_size - digest.size - 8).scrub("")}:sha256:#{digest}"
    end

    private

    # @api private
    # @since 0.1.0
    def read_entry(name)
      data = store.read(name)
      data && coder.load(data)
    end

    # @api private
    # @since 0.2.0
    def fetch_miss(key, name, entry, resolved_version, race_ttl, skip_nil:, expires_in:, expires_at:, version:)
      extended = extend_stale(name, entry, resolved_version, race_ttl)
      value = yield
      if skip_nil && value.nil?
        store.delete(name) if extended
      else
        write(key, value, expires_in: expires_in, expires_at: expires_at, version: version)
      end
      value
    end

    # @api private
    # @since 0.2.0
    def decode_multi(names)
      return {} if names.empty?

      store.read_multi(names).transform_values { |data| coder.load(data) }
    end

    # The version as stored: a String, or nil for none. Versions are compared as Strings, so 3
    # and "3" are the same version.
    #
    # @api private
    # @since 0.1.0
    def version_for(key, version)
      version = version.nil? ? Key.version(key) : version.to_s
      version unless version.nil? || version.empty?
    end

    # @api private
    # @since 0.1.0
    def usable?(entry, version, at: now)
      !entry.nil? && !entry.expired?(at) && entry.version == version
    end

    # Writes an expired entry back for a little longer, so other callers keep using it while
    # this one computes the new value.
    #
    # @return [Boolean] whether the stale entry was extended
    #
    # @api private
    # @since 0.1.0
    def extend_stale(name, entry, version, race_condition_ttl)
      return false unless race_condition_ttl && entry&.expired?(now) && entry.version == version

      expires_at = add_duration!(race_condition_ttl, name: "race_condition_ttl")
      stale = entry.with(expires_at: expires_at)
      store.write(name, coder.dump(stale), expires_at: stale.expires_at)
      true
    end

    # @return [Float, nil] seconds since the epoch
    #
    # @api private
    # @since 0.1.0
    def expiry(expires_in, expires_at)
      duration = validate_numeric!(expires_in, name: "expires_in")
      deadline = validate_expires_at!(expires_at)
      return deadline unless deadline.nil?
      return if duration.nil?

      add_duration!(duration, name: "expires_in")
    end

    # @api private
    # @since 0.2.0
    def add_duration!(duration, name:)
      result = now + duration
      raise ArgumentError, "#{name} produced a non-finite expiry timestamp" unless result.finite?

      result
    end

    # @api private
    # @since 0.2.0
    def validate_numeric!(value, name:, error_class: ArgumentError)
      return nil if value.nil?

      float = finite_float(value)
      return float unless float.nil?

      raise error_class, "#{name} must be a finite real Numeric or nil, got #{value.inspect}"
    end

    # @api private
    # @since 0.2.0
    def validate_expires_at!(value)
      return nil if value.nil?

      float = finite_float(value, allow_time: true)
      return float unless float.nil?

      raise ArgumentError, "expires_at must be a finite Time, finite real Numeric, or nil, got #{value.inspect}"
    end

    # @api private
    # @since 0.2.0
    def finite_float(value, allow_time: false)
      return unless finite_type?(value, allow_time: allow_time)

      float = value.to_f
      float if float.is_a?(Float) && float.finite?
    rescue StandardError
      nil
    end

    # @api private
    # @since 0.2.0
    def finite_type?(value, allow_time:)
      return false unless value.respond_to?(:to_f)

      (allow_time && value.is_a?(Time)) || (value.is_a?(Numeric) && value.real?)
    end

    # @api private
    # @since 0.2.0
    def validate_increment_amount!(amount)
      return if amount.is_a?(Integer)

      raise ArgumentError, "amount must be an Integer, got #{amount.inspect}"
    end

    # @api private
    # @since 0.2.0
    def counter_value(entry, name)
      return 0 if entry.nil?
      return entry.value if entry.value.is_a?(Integer)

      raise InvalidValueError,
        "cannot increment non-integer value of class #{entry.value.class} for key #{name.inspect}"
    end

    # @api private
    # @since 0.1.0
    def now
      clock.call.to_f
    end

    # @api private
    # @since 0.1.0
    def instrument(event, payload = {}, &)
      instrumenter.instrument(event, payload, &)
    end
  end
end
