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
            scheduled_at: envelope.scheduled_at,
            enqueued_at: envelope.enqueued_at,
            concurrency_key: concurrency&.key,
            concurrency_limit: concurrency&.limit,
            concurrency_duration: concurrency&.duration&.ceil,
            concurrency_on_conflict: concurrency&.on_conflict&.to_s,
            metadata: JSON.generate(envelope.metadata),
            created_at: now,
            updated_at: now
          }.merge(newer_columns(envelope))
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

        # Drops backtrace lines first, then shortens the message, until the JSON fits MAX_BYTES.
        #
        # @param error [ErrorInfo]
        # @return [String]
        #
        # @api private
        # @since 0.1.0
        def error_json(error) # rubocop:disable Metrics/AbcSize
          data = error.to_h
          json = JSON.generate(data)
          while json.bytesize > MAX_BYTES && data["backtrace"].any?
            data = data.merge("backtrace" => data["backtrace"][0...(data["backtrace"].size / 2)])
            json = JSON.generate(data)
          end
          return json if json.bytesize <= MAX_BYTES

          # JSON escaping can grow the message, so measure the encoded form.
          overflow = json.bytesize - MAX_BYTES + TRUNCATED.bytesize
          message = data["message"].byteslice(0, [data["message"].bytesize - overflow, 0].max).scrub("")
          JSON.generate(data.merge("message" => message + TRUNCATED))
        end
      end
    end
  end
end
