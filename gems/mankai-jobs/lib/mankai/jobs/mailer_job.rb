# frozen_string_literal: true

module Mankai
  module Jobs
    # Delivers a mailer later. Subclass it in your app, pointing it at the container holding your
    # mailers (your app, or a slice):
    #
    #   # app/jobs/deliver_mail.rb
    #   module Bookshelf
    #     module Jobs
    #       class DeliverMail < Mankai::Jobs::MailerJob
    #         def initialize(mailers: Bookshelf::App, **) = super
    #       end
    #     end
    #   end
    #
    #   enqueuer.call("jobs.deliver_mail", {mailer: "mailers.welcome", input: {name: "Ada", email: "ada@example.com"}})
    #
    # `mailer` must be a key under "mailers." (no other components can be reached), and `input`
    # is passed to the mailer's #deliver as keywords, so keep it JSON: pass ids or plain values
    # and load records inside the mailer.
    #
    # A delivery whose result is not successful is retried (up to 5 runs, by default).
    #
    # @api public
    # @since 0.1.0
    class MailerJob < Job
      # @api private
      # @since 0.1.0
      MAILER_KEY = /\Amailers\.[a-z0-9_]+(\.[a-z0-9_]+)*\z/

      config.queue = "mailers"

      contract do
        required(:mailer).filled(:string)
        optional(:input).hash
      end

      retry_on :delivery_failed, attempts: 5, wait: :exponential

      # @api public
      # @since 0.1.0
      def initialize(mailers: nil, **)
        raise ArgumentError, "#{self.class} needs mailers: (your app or slice)" unless mailers

        @mailers = mailers
        super()
      end

      # @api public
      # @since 0.1.0
      def call(mailer:, input: {})
        return Failure([:unknown_mailer, mailer]) unless MAILER_KEY.match?(mailer) && @mailers.key?(mailer)

        result = @mailers[mailer].deliver(**input.transform_keys(&:to_sym))
        if result.respond_to?(:success?) && !result.success?
          Failure([:delivery_failed, result.respond_to?(:error) ? result.error.to_s : result.inspect])
        else
          Success(result)
        end
      end
    end
  end
end
