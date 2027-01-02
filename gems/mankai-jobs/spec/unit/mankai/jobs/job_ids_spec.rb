# frozen_string_literal: true

require "dry/system"
require "securerandom"

RSpec.describe "job ids" do
  let(:job_class) do
    Class.new(Mankai::Jobs::Job) do
      def call(**)
        Success()
      end
    end
  end

  def build_container(&configure_block)
    job = job_class.new
    Class.new(Dry::System::Container) do
      register "jobs.send_welcome", job
      register "logger", Logger.new(StringIO.new)

      register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
        configure(&configure_block) if configure_block
      end
    end
  end

  it "generates job_ prefixed lowercase ULIDs by default" do
    container = build_container
    container.start(:queue)

    envelope = container["queue.enqueuer"].call("jobs.send_welcome").value!
    expect(envelope.id).to match(/\Ajob_[0-9a-hjkmnp-tv-z]{26}\z/)
    expect(Mankai::Jobs::EnvelopeBuilder::JOB_ID.valid?(envelope.id)).to be(true)
  end

  it "sorts default job ids from one process in enqueue order" do
    container = build_container
    container.start(:queue)
    enqueuer = container["queue.enqueuer"]

    ids = Array.new(3) { enqueuer.call("jobs.send_welcome").value!.id }
    expect(ids.uniq.size).to eq(3)
    expect(ids).to eq(ids.sort)
  end

  it "supports a custom id_generator such as plain ULIDs or UUIDs" do
    ulid_container = build_container { |config| config.id_generator = -> { Mankai::ID::ULID.generate } }
    ulid_container.start(:queue)
    expect(ulid_container["queue.enqueuer"].call("jobs.send_welcome").value!.id)
      .to match(/\A[0-9a-hjkmnp-tv-z]{26}\z/)

    uuid_container = build_container { |config| config.id_generator = -> { SecureRandom.uuid } }
    uuid_container.start(:queue)
    expect(uuid_container["queue.enqueuer"].call("jobs.send_welcome").value!.id)
      .to match(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
  end

  it "raises ConfigurationError at boot for a non-callable id_generator before registering components" do
    container = build_container { |config| config.id_generator = "not-callable" }
    source = container.providers[:queue].source

    expect { container.start(:queue) }.to raise_error(Mankai::Jobs::ConfigurationError, /id_generator/)
    expect(container.keys).not_to include("queue.enqueuer", "queue.backend", "queue.builder", "queue.registry")

    # ProviderSource#start itself stays retry-safe (no ivars memoized or components registered on failure).
    source.config.id_generator = -> { "job_recovered" }
    expect { source.start }.not_to raise_error
    expect(source.provider_container["queue.enqueuer"].call("jobs.send_welcome").value!.id).to eq("job_recovered")
  end

  it "does not invoke id_generator at boot" do
    called = false
    container = build_container do |config|
      config.id_generator = lambda do
        called = true
        "job_custom"
      end
    end

    container.start(:queue)
    expect(called).to be(false)
  end

  it "returns Failure[:invalid_options, message] when id_generator returns an invalid or over-long id" do
    [
      "x" * 40,
      nil,
      "",
      123,
      "é" * 20, # 20 characters, 40 bytes
      "job_\x00abc",
      SecureRandom.bytes(16),
      "job_123".b,
      "\xff\xfe".dup.force_encoding(Encoding::UTF_8),
      "job_123".encode(Encoding::UTF_16BE)
    ].each do |bad_id|
      container = build_container { |config| config.id_generator = -> { bad_id } }
      container.start(:queue)

      result = container["queue.enqueuer"].call("jobs.send_welcome")
      expect(result).to be_failure
      expect(result.failure.first).to eq(:invalid_options)
      expect(result.failure.last).to include("36")
      expect(container["queue.backend"].enqueued).to be_empty
    end
  end

  it "returns Failure[:invalid_options, message] when id_generator has wrong arity or raises" do
    wrong_arity = build_container { |config| config.id_generator = ->(x) { x } }
    wrong_arity.start(:queue)
    arity_result = wrong_arity["queue.enqueuer"].call("jobs.send_welcome")
    expect(arity_result.failure.first).to eq(:invalid_options)
    expect(arity_result.failure.last).to include("zero arguments")

    inner_arg_err = build_container { |config| config.id_generator = -> { Integer("bad") } }
    inner_arg_err.start(:queue)
    inner_result = inner_arg_err["queue.enqueuer"].call("jobs.send_welcome")
    expect(inner_result.failure.first).to eq(:invalid_options)
    expect(inner_result.failure.last).to include("id_generator failed (ArgumentError:")

    overflow = build_container { |config| config.id_generator = -> { raise Mankai::ID::OverflowError, "clock" } }
    overflow.start(:queue)
    overflow_result = overflow["queue.enqueuer"].call("jobs.send_welcome")
    expect(overflow_result.failure.first).to eq(:invalid_options)
    expect(overflow_result.failure.last).to include("Mankai::ID::OverflowError")
    expect(overflow["queue.backend"].enqueued).to be_empty
  end

  it "copies and freezes generated ids so mutable buffers cannot collide in call_many" do
    buffer = +"job_0001"
    container = build_container { |config| config.id_generator = -> { buffer.succ! } }
    container.start(:queue)

    envelopes = container["queue.enqueuer"].call_many([["jobs.send_welcome"], ["jobs.send_welcome"]]).value!
    expect(envelopes.map(&:id)).to eq(%w[job_0002 job_0003])
    expect(envelopes.map(&:id)).to all(be_frozen)
    expect(buffer).not_to be_frozen
  end

  it "accepts ids up to 36 bytes" do
    exact = "a" * 36
    container = build_container { |config| config.id_generator = -> { exact } }
    container.start(:queue)

    expect(container["queue.enqueuer"].call("jobs.send_welcome").value!.id).to eq(exact)
  end

  it "produces distinct monotonic job_ ULIDs across parent and forked child", if: Process.respond_to?(:fork) do
    container = build_container
    container.start(:queue)
    enqueuer = container["queue.enqueuer"]

    # Prime monotonic state before fork.
    pre_fork_id = enqueuer.call("jobs.send_welcome").value!.id
    expect(pre_fork_id).to match(/\Ajob_[0-9a-hjkmnp-tv-z]{26}\z/)

    reader, writer = IO.pipe
    pid = fork do
      reader.close
      child_ids = Array.new(10) { enqueuer.call("jobs.send_welcome").value!.id }
      writer.write(child_ids.join("\n"))
      writer.close
      exit!(0)
    end
    writer.close

    parent_ids = Array.new(10) { enqueuer.call("jobs.send_welcome").value!.id }
    child_ids = reader.read.split("\n")
    reader.close
    _, status = Process.wait2(pid)

    expect(status).to be_success
    expect(child_ids.size).to eq(10)
    expect(parent_ids).to eq(parent_ids.sort)
    expect(child_ids).to eq(child_ids.sort)

    all_ids = [pre_fork_id, *parent_ids, *child_ids]
    expect(all_ids.uniq.size).to eq(21)
    expect(all_ids).to all(match(/\Ajob_[0-9a-hjkmnp-tv-z]{26}\z/))
  end
end
