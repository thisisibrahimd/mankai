# frozen_string_literal: true

module Mankai
  module Jobs
    module Testing
      # Minitest contract tests for the Mankai::Jobs::Backend interface.
      #
      #   require "mankai/jobs/testing/backend_contract"
      #
      #   class MyBackendTest < Minitest::Test
      #     include Mankai::Jobs::Testing::BackendContract
      #
      #     def build_jobs_backend(runner:, clock:)
      #       MyBackend.new(runner: runner, clock: clock)
      #     end
      #
      #     def drain_jobs_backend(backend)
      #       backend.drain
      #     end
      #   end
      #
      # @api public
      # @since 0.2.0
      module BackendContract
        # @api public
        # @since 0.2.0
        def test_backend_pushes_and_runs_a_job
          performed = []
          backend, enqueuer = build_contract_stack(performed: performed)
          begin
            result = enqueuer.call("jobs.contract_record", {value: "one"})
            assert result.success?, "expected enqueue to succeed"
            assert_instance_of Mankai::Jobs::Envelope, result.value!

            drain_jobs_backend(backend)
            assert_equal ["one"], performed
          ensure
            backend.close
          end
        end

        # @api public
        # @since 0.2.0
        def test_backend_pushes_and_runs_many_jobs
          performed = []
          backend, enqueuer = build_contract_stack(performed: performed)
          begin
            result = enqueuer.call_many([
              ["jobs.contract_record", {value: "a"}],
              ["jobs.contract_record", {value: "b"}]
            ])
            assert result.success?, "expected call_many to succeed"
            assert_equal 2, result.value!.size

            drain_jobs_backend(backend)
            assert_equal %w[a b], performed.sort
          ensure
            backend.close
          end
        end

        # @api public
        # @since 0.2.0
        def test_backend_closes_idempotently
          backend, = build_contract_stack(performed: [])
          backend.close
          backend.close
          assert true
        end

        private

        # @api private
        # @since 0.2.0
        def drain_jobs_backend(backend)
          if backend.respond_to?(:drain)
            backend.drain
          elsif backend.respond_to?(:wait_until_idle)
            backend.wait_until_idle(timeout: 5)
          end
        end

        # @api private
        # @since 0.2.0
        def build_contract_stack(performed:)
          job_class = Class.new(Mankai::Jobs::Job) do
            define_method(:call) do |value:|
              performed << value
              Success(value)
            end
          end
          clock = -> { Time.now.utc }
          registry = Mankai::Jobs::Registry::Map.new("jobs.contract_record" => job_class.new)
          runner = Mankai::Jobs::Runner.new(registry: registry, clock: clock)
          builder = Mankai::Jobs::EnvelopeBuilder.new(registry: registry, clock: clock)
          backend = build_jobs_backend(runner: runner, clock: clock)
          [backend, Mankai::Jobs::Enqueuer.new(builder: builder, backend: backend)]
        end
      end
    end
  end
end
