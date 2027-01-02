# frozen_string_literal: true

require "json"

module Mankai
  module Jobs
    module SQL
      # The processes table: workers, dispatchers, schedulers and supervisors register here and
      # send heartbeats; processes that stop sending them are pruned and their jobs failed.
      #
      # @api private
      # @since 0.1.0
      class ProcessRegistry
        # @param store [Store] releases or fails the claims of processes that go away
        #
        # @api private
        # @since 0.1.0
        def initialize(database:, store:)
          @database = database
          @store = store
        end

        # @return [Integer] the new process id
        #
        # @api private
        # @since 0.1.0
        def register(kind:, name:, pid:, hostname:, supervisor_id: nil, metadata: {})
          current = @database.now
          table.insert(
            kind: kind.to_s, name: name, pid: pid, hostname: hostname, supervisor_id: supervisor_id,
            metadata: JSON.generate(metadata), last_heartbeat_at: current, created_at: current
          )
        end

        # @return [Boolean] false if the process row is gone (it was pruned)
        #
        # @api private
        # @since 0.1.0
        def heartbeat(process_id)
          table.where(id: process_id).update(last_heartbeat_at: @database.now).positive?
        end

        # Removes a process. Its claimed jobs are released (graceful) or failed (pruned).
        #
        # @api private
        # @since 0.1.0
        def deregister(process_id, pruned: false)
          if pruned
            @store.rescue_claims_of(process_id, pruned_error(process_id))
          else
            @store.release_claims(process_id)
          end
          table.where(id: process_id).delete
        end

        # Removes a process that exited without deregistering, failing its claimed jobs with
        # `error`.
        #
        # @api private
        # @since 0.1.0
        def remove_exited(process_id, error)
          @store.rescue_claims_of(process_id, error)
          table.where(id: process_id).delete
        end

        # Deregisters processes whose last heartbeat is older than `alive_threshold` seconds,
        # failing their claimed jobs.
        #
        # @return [Integer] how many processes were pruned
        #
        # @api private
        # @since 0.1.0
        def prune(alive_threshold:, excluding: nil)
          cutoff = @database.now - alive_threshold
          candidates = table.where(Sequel[:last_heartbeat_at] < cutoff)
          candidates = candidates.exclude(id: excluding) if excluding
          candidates.select_map(:id).count { |process_id| prune_one(process_id, cutoff) }
            .tap { |size| @database.event(:prune_processes, size: size) if size.positive? }
        end

        # @api private
        # @since 0.1.0
        def find(**conditions)
          table.where(conditions).first
        end

        # @return [Array<Integer>] ids of the processes a supervisor started
        #
        # @api private
        # @since 0.1.0
        def ids_supervised_by(supervisor_id)
          table.where(supervisor_id: supervisor_id).select_map(:id)
        end

        private

        # Deletes the row only if no other process pruned it, or it heartbeat, meanwhile.
        #
        # @api private
        # @since 0.1.0
        def prune_one(process_id, cutoff)
          deleted = @database.transaction do
            row = @database.skip_locked(table.where(id: process_id).where(Sequel[:last_heartbeat_at] < cutoff)).first
            row && table.where(id: process_id).delete.positive?
          end
          return false unless deleted

          @store.rescue_claims_of(process_id, pruned_error(process_id))
          true
        end

        # @api private
        # @since 0.1.0
        def pruned_error(process_id)
          ProcessPrunedError.new("process #{process_id} stopped sending heartbeats")
        end

        # @api private
        # @since 0.1.0
        def table
          @database.table(:processes)
        end
      end
    end
  end
end
