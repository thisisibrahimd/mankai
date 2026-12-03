# frozen_string_literal: true

require "mankai/jobs/testing"

RSpec.describe "mankai-jobs in a Hanami app", :db do
  include Mankai::Jobs::Testing

  let(:enqueuer) { Hanami.app["queue.enqueuer"] }
  let(:greetings) { Hanami.app["repos.greeting_repo"] }

  before { jobs_backend.clear }

  describe "slices" do
    let(:admin_enqueuer) { Admin::Slice["queue.enqueuer"] }

    it "stores slice-qualified keys, and runs slice jobs from the shared backend" do
      envelope = admin_enqueuer.call("jobs.import", {name: "Grace"}).value!

      expect(envelope.job).to eq("admin:jobs.import")
      expect(Admin::Slice["queue.backend"]).to equal(jobs_backend)
      expect(jobs_backend.drain.map(&:status)).to eq([:succeeded])
      expect(greetings.all.map(&:message)).to eq(["Imported Grace (admin slice)"])
    end

    it "lets the app enqueue a slice's job by its qualified key" do
      expect { enqueuer.call("admin:jobs.import", {name: "Ada"}) }.to enqueue_job("admin:jobs.import").with(name: "Ada")
    end

    it "keeps each container's jobs to itself" do
      expect(admin_enqueuer.call("jobs.record_greeting", {name: "x"}).failure.first).to eq(:unknown_job)
      expect(enqueuer.call("admin:jobs.missing").failure.first).to eq(:unknown_job)
      expect(enqueuer.call("nope:jobs.import").failure.first).to eq(:unknown_job)
    end
  end

  describe "mailers" do
    it "delivers a mailer later" do
      delivery_method = Hanami.app["mailers.delivery_method"]
      delivery_method.clear

      outcomes = perform_enqueued_jobs do
        enqueuer.call("jobs.deliver_mail", {mailer: "mailers.welcome", input: {name: "Ada", email: "ada@demo.test"}})
      end

      expect(outcomes.map(&:status)).to eq([:succeeded])
      message = delivery_method.deliveries.first.message
      expect(message.to).to eq(["ada@demo.test"])
      expect(message.subject).to eq("Welcome, Ada!")
      expect(message.text_body).to include("Welcome aboard, Ada!")
    end
  end

  describe "locale" do
    it "runs jobs in the locale they were enqueued in" do
      i18n = Hanami.app["i18n"]
      i18n.with_locale(:de) { enqueuer.call("jobs.greet_in_locale", {name: "Ada"}) }
      enqueuer.call("jobs.greet_in_locale", {name: "Bob"})

      jobs_backend.drain
      expect(greetings.all.map(&:message)).to contain_exactly("Hallo, Ada!", "Hello, Bob!")
    end
  end

  describe "job controls" do
    it "keeps one batch pending at a time, and records what each run did" do
      first = enqueuer.call("jobs.record_greetings", {batch: "a", names: ["Ada", "Bob"]}).value!
      expect(enqueuer.call("jobs.record_greetings",
        {batch: "a", names: ["Cy"]})).to eq(Dry::Monads::Failure[:duplicate, first.id])

      expect(jobs_backend.drain.map { [_1.status, _1.output] }).to eq([[:succeeded, {"recorded" => 2}]])
      expect(greetings.all.map(&:message)).to eq(["Hello, Ada! (a)", "Hello, Bob! (a)"])
      expect(enqueuer.call("jobs.record_greetings", {batch: "a", names: ["Cy"]})).to be_success
    end
  end

  describe "events" do
    it "publishes on the app's notifications bus" do
      events = []
      Hanami.app["notifications"].subscribe(:"mankai.jobs.enqueue") { |event| events << event[:envelope].job }

      enqueuer.call("jobs.record_greeting", {name: "Ada"})
      expect(events).to eq(["jobs.record_greeting"])
    end
  end
end
