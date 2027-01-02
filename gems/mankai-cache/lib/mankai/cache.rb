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
  # :reek:DataClump
  # :reek:TooManyMethods { max_methods: 31 }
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

    # Immutable default cache settings.
    #
    # @api private
    # @since 0.2.0
    Config = Data.define(:namespace, :expires_in, :max_key_size, :clock)

    # Captures options for handling a cache fetch miss without a 9-argument helper call.
    #
    # @api private
    # @since 0.2.0
    FetchRequest = Data.define(
      :key, :name, :resolved_version, :race_ttl, :skip_nil, :expires_in, :expires_at, :version
    ) do
      # @api private
      # @since 0.2.0
      # :reek:NilCheck
      def skip_value?(value)
        skip_nil && value.nil?
      end

      # @api private
      # @since 0.2.0
      def write_to(cache, value)
        cache.write(key, value, expires_in: expires_in, expires_at: expires_at, version: version)
      end
    end

    # Pure validation, expiry calculation, and entry usability helpers.
    #
    # @api private
    # @since 0.2.0
    module Ttl
      module_function

      # @api private
      # @since 0.2.0
      def resolve(now:, expires_in:, expires_at:)
        duration = validate_numeric(expires_in, name: "expires_in")
        deadline = validate_expires_at(expires_at)
        return deadline if deadline
        return unless duration

        add_duration(now, duration, name: "expires_in")
      end

      # @api private
      # @since 0.2.0
      def add_duration(now, duration, name:)
        result = now + duration
        raise ArgumentError, "#{name} produced a non-finite expiry timestamp" unless result.finite?

        result
      end

      # @api private
      # @since 0.2.0
      # :reek:NilCheck
      def validate_numeric(value, name:, error_class: ArgumentError)
        return nil if value.nil?

        float = Entry.finite_float(value)
        return float if float

        raise error_class, "#{name} must be a finite real Numeric or nil, got #{value.inspect}"
      end

      # @api private
      # @since 0.2.0
      # :reek:NilCheck
      def validate_expires_at(value)
        return nil if value.nil?

        float = value.is_a?(Time) ? finite_time_float(value) : Entry.finite_float(value)
        return float if float

        raise ArgumentError, "expires_at must be a finite Time, finite real Numeric, or nil, got #{value.inspect}"
      end

      # @api private
      # @since 0.2.0
      def finite_time_float(time)
        float = time.to_f
        float if float.finite?
      end

      # @api private
      # @since 0.2.0
      def validate_increment_amount(amount)
        return if amount.is_a?(Integer)

        raise ArgumentError, "amount must be an Integer, got #{amount.inspect}"
      end

      # @api private
      # @since 0.2.0
      # :reek:NilCheck
      def version_for(key, version)
        resolved = version.nil? ? Key.version(key) : version.to_s
        resolved unless resolved.nil? || resolved.empty?
      end

      # @api private
      # @since 0.2.0
      def usable?(entry, version, at:)
        entry ? !entry.expired?(at) && entry.version == version : false
      end

      # @api private
      # @since 0.2.0
      def stale_match?(entry, version, at:)
        entry ? entry.expired?(at) && entry.version == version : false
      end

      # @api private
      # @since 0.2.0
      def compute_missing(unique_keys, found)
        unique_keys.each_with_object({}) do |key, computed|
          computed[key] = yield(key) unless found.key?(key)
        end
      end

      # @api private
      # @since 0.2.0
      def counter_value(entry, name)
        return 0 unless entry

        stored = entry.value
        return stored if stored.is_a?(Integer)

        raise InvalidValueError,
          "cannot increment non-integer value of class #{stored.class} for key #{name.inspect}"
      end
    end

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
    attr_reader :store, :coder, :instrumenter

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
    # :reek:LongParameterList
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
      Ttl.validate_numeric(expires_in, name: "expires_in", error_class: ConfigurationError)

      @store = store
      @coder = coder
      @instrumenter = instrumenter
      @config = Config.new(
        namespace: namespace&.to_s,
        expires_in: expires_in,
        max_key_size: max_key_size,
        clock: clock
      )
    end

    # @api public
    # @since 0.1.0
    def namespace
      @config.namespace
    end

    # @api public
    # @since 0.1.0
    def expires_in
      @config.expires_in
    end

    # @api public
    # @since 0.1.0
    def max_key_size
      @config.max_key_size
    end

    # @api public
    # @since 0.1.0
    def clock
      @config.clock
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
        payload[:hit] = Ttl.usable?(entry, Ttl.version_for(key, version), at: now)
        payload[:hit] ? entry.value : nil
      end
    end

    # @return [Hash{Object => Object}] the values found, by the keys given (misses are left out)
    #
    # @api public
    # @since 0.1.0
    def read_multi(*keys, version: nil)
      key_to_name = keys.uniq.to_h { |key| [key, key_for(key)] }
      store_names = key_to_name.values.uniq
      instrument(:read_multi, keys: store_names) do |payload|
        found, hits = collect_multi_hits(key_to_name, decode_multi(store_names), version)
        payload[:hits] = hits.uniq if instrumenter.notifications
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
        deadline = Ttl.resolve(now: now, expires_in: expires_in, expires_at: expires_at)
        entry = Entry.new(value: value, expires_at: deadline, version: Ttl.version_for(key, version))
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
      deadline = Ttl.resolve(now: now, expires_in: expires_in, expires_at: expires_at)
      entries = values.to_h do |key, value|
        entry = Entry.new(value: value, expires_at: deadline, version: Ttl.version_for(key, version))
        [key_for(key), coder.dump(entry)]
      end
      instrument(:write_multi, keys: entries.keys) do
        store.write_multi(entries, expires_at: deadline)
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
    # :reek:BooleanParameter
    # :reek:ControlParameter
    # :reek:LongParameterList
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

      request = build_fetch_request(
        key,
        skip_nil: skip_nil, race_condition_ttl: race_condition_ttl,
        expires_in: expires_in, expires_at: expires_at, version: version
      )
      instrument(:fetch, key: request.name) do |payload|
        entry = force ? nil : read_entry(request.name)
        payload[:hit] = Ttl.usable?(entry, request.resolved_version, at: now)
        payload[:hit] ? entry.value : fetch_miss(request, entry) { yield(key) }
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
    # :reek:BooleanParameter
    # :reek:ControlParameter
    def fetch_multi(*keys, skip_nil: false, expires_in: self.expires_in, expires_at: nil, version: nil, &)
      raise ArgumentError, "fetch_multi needs a block to compute missing values" unless block_given?

      Ttl.resolve(now: now, expires_in: expires_in, expires_at: expires_at)
      unique_keys = keys.uniq
      found = read_multi(*unique_keys, version: version)
      computed = Ttl.compute_missing(unique_keys, found, &)
      to_write = skip_nil ? computed.compact : computed
      write_multi(to_write, expires_in: expires_in, expires_at: expires_at, version: version) if to_write.any?
      unique_keys.to_h { |key| [key, found.fetch(key) { computed[key] }] }
    end

    # @api public
    # @since 0.1.0
    def exist?(key, version: nil)
      name = key_for(key)
      instrument(:exist, key: name) do |payload|
        payload[:hit] = Ttl.usable?(read_entry(name), Ttl.version_for(key, version), at: now)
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
      Ttl.validate_increment_amount(amount)
      Ttl.resolve(now: now, expires_in: expires_in, expires_at: nil)
      name = key_for(key)
      resolved_version = Ttl.version_for(key, version)
      instrument(:increment, key: name, amount: amount) do
        value = nil
        store.update(name) do |data|
          value, encoded, expires_at = next_counter_entry(
            data, amount: amount, name: name, version: resolved_version, expires_in: expires_in
          )
          [encoded, expires_at]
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
      Ttl.validate_increment_amount(amount)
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
    def collect_multi_hits(key_to_name, decoded, version)
      current_time = now
      found = {}
      hits = []
      key_to_name.each do |key, name|
        entry = decoded[name]
        next unless Ttl.usable?(entry, Ttl.version_for(key, version), at: current_time)

        found[key] = entry.value
        hits << name
      end
      [found, hits]
    end

    # @api private
    # @since 0.2.0
    # :reek:LongParameterList
    def build_fetch_request(key, skip_nil:, race_condition_ttl:, expires_in:, expires_at:, version:)
      current_time = now
      race_ttl = Ttl.validate_numeric(race_condition_ttl, name: "race_condition_ttl")
      Ttl.add_duration(current_time, race_ttl, name: "race_condition_ttl") if race_ttl
      Ttl.resolve(now: current_time, expires_in: expires_in, expires_at: expires_at)
      FetchRequest.new(
        key: key, name: key_for(key), resolved_version: Ttl.version_for(key, version),
        race_ttl: race_ttl, skip_nil: skip_nil, expires_in: expires_in, expires_at: expires_at, version: version
      )
    end

    # @api private
    # @since 0.2.0
    def fetch_miss(request, entry)
      extended_name = extend_stale(request, entry)
      value = yield
      if request.skip_value?(value)
        store.delete(extended_name) if extended_name
      else
        request.write_to(self, value)
      end
      value
    end

    # @api private
    # @since 0.2.0
    def decode_multi(names)
      return {} if names.empty?

      store.read_multi(names).transform_values { |data| coder.load(data) }
    end

    # Writes an expired entry back for a little longer, so other callers keep using it while
    # this one computes the new value.
    #
    # @return [String, nil] the extended store key name, or nil if not extended
    #
    # @api private
    # @since 0.1.0
    def extend_stale(request, entry)
      race_ttl = request.race_ttl
      return nil unless race_ttl && Ttl.stale_match?(entry, request.resolved_version, at: now)

      expires_at = Ttl.add_duration(now, race_ttl, name: "race_condition_ttl")
      stale = entry.with(expires_at: expires_at)
      store.write(request.name, coder.dump(stale), expires_at: stale.expires_at)
      request.name
    end

    # @api private
    # @since 0.2.0
    def next_counter_entry(data, amount:, name:, version:, expires_in:)
      current_time = now
      entry = data && coder.load(data)
      entry = nil unless Ttl.usable?(entry, version, at: current_time)
      value = Ttl.counter_value(entry, name) + amount
      expires_at = entry ? entry.expires_at : Ttl.resolve(now: current_time, expires_in: expires_in, expires_at: nil)
      [value, coder.dump(Entry.new(value: value, expires_at: expires_at, version: version)), expires_at]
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
