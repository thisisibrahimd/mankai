# frozen_string_literal: true

require "json"

module Mankai
  module Jobs
    module SQL
      # Turns Envelopes into job record rows, and errors into stored JSON. No database access.
      # Reading a row back is Record's job.
      #
      # @api private
      # @since 0.1.0
      module Records
        # Stored errors and outputs are kept under MySQL's TEXT limit (65,535 bytes), with room
        # to spare.
        #
        # @api private
        # @since 0.1.0
        MAX_BYTES = 60_000

        # @api private
        # @since 0.1.0
        TRUNCATED = "... [truncated]"

        # @api private
        # @since 0.3.0
        MAX_DEPTH = 64
        private_constant :MAX_DEPTH

        module_function

        # @return [Hash] the job record row for a new envelope
        #
        # @api private
        # @since 0.1.0
        def row(envelope, now)
          concurrency = envelope.concurrency
          {
            uuid: envelope.id,
            job: envelope.job,
            args: JSON.generate(envelope.args),
            queue: envelope.queue,
            priority: envelope.priority,
            attempts: envelope.attempts,
            scheduled_at: utc(envelope.scheduled_at),
            enqueued_at: utc(envelope.enqueued_at),
            concurrency_key: concurrency&.key,
            concurrency_limit: concurrency&.limit,
            concurrency_duration: concurrency&.duration&.ceil,
            concurrency_on_conflict: concurrency&.on_conflict&.to_s,
            metadata: JSON.generate(envelope.metadata),
            created_at: now,
            updated_at: now
          }.merge(newer_columns(envelope))
        end

        # @api private
        # @since 0.3.0
        def utc(value)
          return nil if value.nil?
          return value.getutc if value.is_a?(Time)
          return value.to_time.getutc if value.respond_to?(:to_time)

          value
        end

        # Columns added by the add_mankai_jobs_controls migration, only when a job uses them, so
        # databases without that migration keep working for jobs that do not.
        #
        # @api private
        # @since 0.1.0
        def newer_columns(envelope)
          columns = {}
          if envelope.unique
            columns[:unique_key] = envelope.unique.key
            columns[:unique_period] = envelope.unique.period&.ceil
          end
          columns[:preserve_finished] = envelope.preserve_finished unless envelope.preserve_finished.nil?
          columns
        end

        # Drops backtrace lines first, then shortens message and class, until the JSON fits
        # MAX_BYTES. Sanitizes non-UTF-8 / binary strings so encoding errors never abort failure
        # recording.
        #
        # @param error [ErrorInfo]
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def error_json(error)
          data = normalize_error_hash(error)
          json = JSON.generate(data)

          while json.bytesize > MAX_BYTES && data["backtrace"].any?
            data = data.merge("backtrace" => data["backtrace"][0...(data["backtrace"].size / 2)])
            json = JSON.generate(data)
          end
          return json if json.bytesize <= MAX_BYTES

          data, json = truncate_field(data, "message", json)
          return json if json.bytesize <= MAX_BYTES

          truncate_field(data, "class", json).last
        end

        # Encodes metadata to valid UTF-8 JSON, falling back to recursive sanitization if the
        # payload contains binary/invalid-UTF-8 strings, non-finite floats, cycles, or broken
        # custom #to_json implementations.
        #
        # @param value [Object]
        # @return [String]
        #
        # @api private
        # @since 0.3.0
        def safe_json(value)
          json = JSON.generate(value)
          return json if valid_utf8_json?(json)

          JSON.generate(sanitize_for_json(value))
        rescue StandardError, SystemStackError
          JSON.generate(sanitize_for_json(value))
        end

        # @param json [Object]
        # @return [Boolean]
        #
        # @api private
        # @since 0.3.0
        def valid_utf8_json?(json)
          json.is_a?(String) && json.encoding == Encoding::UTF_8 && json.valid_encoding?
        end

        # @api private
        # @since 0.3.0
        def normalize_error_hash(error)
          raw = sanitize_for_json(error ? error.to_h : {})
          if raw.is_a?(Hash)
            {
              "class" => raw["class"].to_s,
              "message" => raw["message"].to_s,
              "backtrace" => Array(raw["backtrace"])
            }
          else
            {"class" => raw.to_s, "message" => "", "backtrace" => []}
          end
        end

        # @api private
        # @since 0.3.0
        def truncate_field(data, field, json)
          value = data[field].to_s
          limit = [value.bytesize - (json.bytesize - MAX_BYTES + TRUNCATED.bytesize), 0].max
          loop do
            updated = data.merge(field => truncated_prefix(value, limit))
            candidate = JSON.generate(updated)
            return [updated, candidate] if candidate.bytesize <= MAX_BYTES || limit.zero?

            limit = [limit / 2, limit - (candidate.bytesize - MAX_BYTES), 0].max
          end
        end

        # @api private
        # @since 0.3.0
        def truncated_prefix(message, limit)
          message.byteslice(0, limit).to_s.scrub("") + TRUNCATED
        end

        # @api private
        # @since 0.3.0
        def sanitize_for_json(value, seen: {}.compare_by_identity, depth: 0)
          return "[max depth exceeded]" if depth >= MAX_DEPTH

          case value
          when String then sanitize_string(value)
          when Symbol then sanitize_string(value.to_s)
          when Float then value.finite? ? value : value.to_s
          when Integer, true, false, nil then value
          when Array then sanitize_array(value, seen: seen, depth: depth)
          when Hash then sanitize_hash(value, seen: seen, depth: depth)
          else sanitize_string(safe_to_s(value))
          end
        end

        # @api private
        # @since 0.3.0
        def sanitize_array(array, seen:, depth:)
          return "[circular]" if seen.key?(array)

          seen[array] = true
          array.map { |item| sanitize_for_json(item, seen: seen, depth: depth + 1) }
        ensure
          seen.delete(array)
        end

        # @api private
        # @since 0.3.0
        def sanitize_hash(hash, seen:, depth:)
          return "[circular]" if seen.key?(hash)

          seen[hash] = true
          hash.each_with_object({}) do |(key, val), result|
            result[sanitize_string(safe_to_s(key))] = sanitize_for_json(val, seen: seen, depth: depth + 1)
          end
        ensure
          seen.delete(hash)
        end

        # @api private
        # @since 0.3.0
        def sanitize_string(str)
          plain = str.instance_of?(String) ? str : String.new(str)
          if plain.encoding == Encoding::UTF_8
            plain.valid_encoding? ? plain : plain.scrub
          else
            plain.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).scrub
          end
        rescue EncodingError
          plain.b.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end

        # @api private
        # @since 0.3.0
        def safe_to_s(value)
          value.to_s
        rescue StandardError
          value.class.name.to_s
        end
      end
    end
  end
end
