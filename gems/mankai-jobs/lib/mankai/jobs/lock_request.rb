# frozen_string_literal: true

module Mankai
  module Jobs
    # What a job's concurrency and unique rules need to build the locks for one enqueue. Each rule
    # reads only the fields it uses.
    #
    # `args` are the loaded arguments (Symbol keys); `serialized_args` the stored, JSON-safe ones
    # (String keys); `queue` the final queue name.
    #
    # @api private
    # @since 0.1.0
    LockRequest = Data.define(:job_key, :args, :serialized_args, :queue, :now, :serializer) do
      # @api private
      # @since 0.3.0
      def initialize(serializer: Serializer.default, **)
        super(serializer: serializer, **)
      end
    end
  end
end
