# frozen_string_literal: true

module Mankai
  module Jobs
    # Base class for jobs. See Performable for everything a job can declare.
    #
    # In a Hanami app, put jobs in `app/jobs/` (registered as "jobs.<name>"), inherit from your
    # app's own base class (`app/job.rb`), inject dependencies with Deps, and implement #call
    # with keyword arguments:
    #
    #   module MyApp
    #     module Jobs
    #       class SendWelcome < MyApp::Job
    #         config.queue = "mailers"
    #
    #         contract do
    #           required(:user_id).filled(:integer)
    #         end
    #
    #         retry_on Net::ReadTimeout, attempts: 5
    #         discard_on :user_missing
    #
    #         include Deps["repos.user_repo", "operations.send_welcome"]
    #
    #         def call(user_id:)
    #           user = user_repo.find(user_id) or return Failure(:user_missing)
    #           send_welcome.(user)
    #         end
    #       end
    #     end
    #   end
    #
    # #call may return:
    # - a Success, or any non-Result value: the job succeeded
    # - #discard(reason): finish without recording a failure
    # - #retry_later(reason, wait:): retry, bounded by max_attempts
    # - #snooze(wait): run again after `wait` seconds, without using up an attempt
    # - any other Failure, or a raised error: handled by the first retry_on/discard_on rule that
    #   matches (the subclass's rules in declaration order, then its parent's), else retried per
    #   max_attempts/backoff, then recorded as failed
    #
    # @api public
    # @since 0.1.0
    class Job
      include Performable

      # @api public
      # @since 0.1.0
      def call(**)
        raise NotImplementedError, "#{self.class} must implement #call"
      end
    end
  end
end
