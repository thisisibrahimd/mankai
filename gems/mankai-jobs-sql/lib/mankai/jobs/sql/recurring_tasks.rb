# frozen_string_literal: true

require "json"

module Mankai
  module Jobs
    module SQL
      # Recurring tasks added at runtime, without a deploy. Schedulers with
      # `dynamic_recurring_tasks: true` read them on every reload.
      #
      # @api private
      # @since 0.1.0
      class RecurringTasks
        # @api private
        # @since 0.1.0
        def initialize(database:)
          @database = database
        end

        # @param task [Recurring::Task] a validated task (see Recurring.build)
        # @raise [ConfigurationError] if a task with the same key exists
        #
        # @api private
        # @since 0.1.0
        def add(task)
          current = @database.now
          table.insert(
            key: task.key, job: task.job, schedule: task.schedule, args: JSON.generate(Serializer.dump(task.args)),
            queue: task.queue, priority: task.priority, description: task.description,
            created_at: current, updated_at: current
          )
          true
        rescue Sequel::UniqueConstraintViolation
          raise ConfigurationError, "a recurring task #{task.key.inspect} is already scheduled"
        end

        # @return [Boolean] whether a task was removed
        #
        # @api private
        # @since 0.1.0
        def remove(key)
          table.where(key: key.to_s).delete.positive?
        end

        # @return [Hash{String => Hash}] the stored definitions, for Recurring.build
        #
        # @api private
        # @since 0.1.0
        def definitions
          table.order(:key).all.to_h do |row|
            [row[:key], {job: row[:job], schedule: row[:schedule], args: JSON.parse(row[:args]),
                         queue: row[:queue], priority: row[:priority], description: row[:description]}.compact]
          end
        end

        private

        # @api private
        # @since 0.1.0
        def table
          @database.table(:recurring_tasks)
        end
      end
    end
  end
end
