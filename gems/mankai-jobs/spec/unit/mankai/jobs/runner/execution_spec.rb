# frozen_string_literal: true

RSpec.describe Mankai::Jobs::Runner::Execution do
  let(:clock) { FakeClock.new }
  let(:job_class) do
    Class.new(Mankai::Jobs::Job) do
      contract { required(:n).filled(:integer) }

      def call(n:)
        Success(n * 2)
      end
    end
  end
  let(:job) { job_class.new }
  let(:runner) do
    Mankai::Jobs::Runner.new(registry: Mankai::Jobs::Registry::Map.new("jobs.double" => job), clock: clock)
  end

  def envelope(args)
    Mankai::Jobs::Envelope.new(
      id: "id", job: "jobs.double", args: args, queue: "default", priority: 0,
      scheduled_at: nil, attempts: 0, enqueued_at: clock.now, concurrency: nil
    )
  end

  def execution(args)
    described_class.new(runner: runner, envelope: envelope(args), interrupted: -> { false })
  end

  it "keeps each run's job and arguments on the execution, not on the shared job" do
    first = execution({"n" => 2})
    second = execution({"n" => 5})

    expect([first.call.value, second.call.value].map(&:value!)).to eq([4, 10])
    expect([first.args, second.args]).to eq([{n: 2}, {n: 5}])
    expect(first.job).to equal(job)
    expect(job.instance_variables).to be_empty
  end

  it "fails without running the job when the arguments break its contract" do
    run = execution({"n" => "two"})

    expect(run.call).to have_attributes(status: :failed)
    expect(run.call.error.class_name).to eq("Mankai::Jobs::InvalidArguments")
    expect(run.args).to be_nil
  end
end
