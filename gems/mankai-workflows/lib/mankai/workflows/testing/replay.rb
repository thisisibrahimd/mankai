# frozen_string_literal: true

require "dry/monads"
require "json"

module Mankai
  module Workflows
    module Testing
      # Replays an exported workflow history against current workflow code to catch
      # non-determinism before deploy.
      #
      # @api public
      # @since 0.1.0
      module Replay
        extend Dry::Monads[:result]

        class << self
          # Replays `history` against `workflow` (a {Workflow} class or instance).
          #
          # @param history [String, Hash, Array<HistoryEvent, Hash>]
          # @param workflow [Class<Workflow>, Workflow]
          # @param guard_calls [Boolean]
          # @param search_attributes [Hash] optional declared search attributes
          # @return [Dry::Monads::Result] Success(:replayed) or Failure(message)
          #
          # @api public
          # @since 0.1.0
          def call(history, workflow, guard_calls: false, search_attributes: {})
            metadata, events = parse_history(history)
            return Failure("History is empty") if events.empty?

            instance = workflow.is_a?(Class) ? workflow.new : workflow
            run = build_replay_run(metadata, events, instance)
            declarations = SearchAttributes.validate_declarations!(search_attributes)
            replayer = Engine::Replayer.new(guard_calls: guard_calls, search_declarations: declarations)
            replayer.call(workflow: instance, run: run, history: events, registry: nil, read_only: true)
            Success(:replayed)
          rescue NonDeterminismError, IllegalCallError => exception
            Failure(exception.message)
          rescue JSON::ParserError, ArgumentError => exception
            Failure("Invalid history format: #{exception.message}")
          end

          # Exports a run's metadata and events to the canonical replay JSON string.
          #
          # @param run [RunDescription]
          # @param events [Array<HistoryEvent>]
          # @return [String]
          #
          # @api public
          # @since 0.1.0
          def export_json(run:, events:)
            JSON.pretty_generate(
              {
                "workflow_id" => run.workflow_id,
                "run_id" => run.run_id,
                "type" => run.type,
                "events" => events.map(&:to_h)
              }
            )
          end

          private

          # @api private
          # @since 0.1.0
          def parse_history(input)
            parsed = input.is_a?(String) ? JSON.parse(input) : input
            case parsed
            when Hash
              raw_events = parsed["events"] || parsed[:events] || []
              [parsed, raw_events.map { |evt| HistoryEvent.from_h(evt) }]
            when Array
              [{}, parsed.map { |evt| HistoryEvent.from_h(evt) }]
            else
              raise ArgumentError, "Expected JSON String, Hash, or Array of events, got #{input.class}"
            end
          end

          # @api private
          # @since 0.1.0
          def build_replay_run(metadata, events, instance)
            started_data, started_at = started_event_info(events)
            RunDescription.new(
              workflow_id: metadata_field(metadata, :workflow_id, "replay_wf"),
              run_id: metadata_field(metadata, :run_id, "run_00000000000000000000000000"),
              type: metadata_field(metadata, :type, started_data.fetch("type", instance.class.name || "workflow")),
              status: Status::RUNNING,
              queue: started_data.fetch("queue", DEFAULT_QUEUE),
              input: started_data.fetch("input", {}),
              memo: started_data["memo"],
              continuation_count: started_data.fetch("continuation_count", 0),
              child_depth: started_data.fetch("child_depth", 0),
              parent_workflow_id: started_data["parent_workflow_id"],
              parent_seq: started_data["parent_seq"],
              parent_close_policy: started_data["parent_close_policy"],
              history_length: events.length,
              started_at: started_at,
              updated_at: events.last.recorded_at || started_at
            )
          end

          # @api private
          # @since 0.1.0
          def started_event_info(events)
            started = events.find { |evt| evt.type == Engine::Events::WORKFLOW_STARTED }
            return [{}, Time.utc(2026, 1, 1)] unless started

            [started.data, started.recorded_at || Time.utc(2026, 1, 1)]
          end

          # @api private
          # @since 0.1.0
          def metadata_field(metadata, key, fallback)
            value = metadata.key?(key.name) ? metadata[key.name] : metadata[key]
            (value || fallback).to_s
          end
        end
      end
    end
  end
end
