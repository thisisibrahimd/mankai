# frozen_string_literal: true

require "delegate"
require "dry/monitor"
require "dry/system"
require_relative "spec_helper"

RSpec.describe "Mankai::Workflows & Mankai::Workflows::SQL Hardening Suite" do
  let(:inputs) { Mankai::Hardening::AdversarialInputs }
  let(:probes) { Mankai::Hardening::Probes }

  let(:stateful_workflow) do
    Class.new(Mankai::Workflows::Workflow) do
      signal :approve
      query :stage do
        @stage || "init"
      end

      def run(amount: 0, wait_for_approval: false)
        @stage = "running"
        step = activity!("activities.double", amount: amount)
        if wait_for_approval
          @stage = "awaiting_approval"
          sig = wait_for(:approve)
          @stage = "approved"
          return {"doubled" => step, "by" => sig.data["by"]}
        end

        @stage = "done"
        {"doubled" => step}
      end
    end
  end

  let(:double_activity) do
    Class.new(Mankai::Workflows::Activity) do
      def call(amount:)
        amount * 2
      end
    end
  end

  describe "Layer 1: Adversarial inputs and strict boundary validation" do
    it "rejects cyclic, excessively deep, invalid-encoding, and non-finite Values without crashing" do
      bad_values = [
        inputs.cyclic_array,
        inputs.cyclic_hash_value,
        inputs.cyclic_hash_key,
        inputs.deep_nested_array(70),
        inputs.deep_nested_hash(70),
        Float::NAN,
        Float::INFINITY,
        -Float::INFINITY,
        Object.new,
        Time.now.utc,
        *inputs.invalid_encoding_strings
      ]

      bad_values.each do |bad|
        res = Mankai::Workflows::Values.validate_and_normalize(bad)
        expect(res).to be_failure, "expected Failure for #{bad.inspect}"
        expect(res.failure).to be_a(Mankai::Workflows::Problem)
        expect(res.failure.type).to eq("validation")
      end

      dag_res = Mankai::Workflows::Values.validate_and_normalize(inputs.shared_dag)
      expect(dag_res).to be_success
      expect(dag_res.value!["left"]).to eq({"id" => 1, "tags" => %w[a b]})
    end

    it "rejects hostile ID delimiters, RetryPolicy numerics, Timeouts, and SQL identifiers" do
      [nil, "a" * 9, 123, *inputs.invalid_encoding_strings].each do |bad_delim|
        expect { Mankai::Workflows::IDs.new(delimiter: bad_delim) }
          .to raise_error(Mankai::Workflows::ConfigurationError)
      end

      inputs.hostile_numerics.reject { |v| v.is_a?(Integer) && v.positive? }.each do |bad_num|
        expect { Mankai::Workflows::RetryPolicy.new(max_attempts: bad_num) }
          .to raise_error(ArgumentError)
      end
      inputs.hostile_numerics.reject { |v| v == 0 }.each do |bad_delay|
        expect { Mankai::Workflows::RetryPolicy.new(delay: bad_delay) }
          .to raise_error(ArgumentError)
      end

      policy = Mankai::Workflows::RetryPolicy.new(backoff: :exponential, delay: 1, max_delay: 60)
      expect(policy.delay_for(10_000, random: Random.new(1))).to eq(60.0)

      bad_prefixes = [
        "", " ", "123_", "WF_", "wf_; DROP TABLE runs;--", "../wf", "a\x00b",
        nil, 42, *inputs.invalid_encoding_strings
      ]
      bad_prefixes.each do |bad_prefix|
        expect { Mankai::Workflows::SQL::Tables.new(bad_prefix) }
          .to raise_error(Mankai::Workflows::ConfigurationError)
      end

      ["ActiveRecord", "Sequel; exit", "", nil, 123].each do |bad_dsl|
        expect { Mankai::Workflows::SQL::Migration.render(migration_dsl: bad_dsl) }
          .to raise_error(Mankai::Workflows::ConfigurationError)
      end
    end

    it "guards Client boundaries against hostile workflow ids, limits, and non-serializable inputs" do
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"order" => stateful_workflow},
        activities: {"activities.double" => double_activity}
      )

      inputs.wrong_types.each do |bad_id|
        expect(env.client.describe(bad_id)).to be_failure
        expect(env.client.history(bad_id)).to be_failure
        expect(env.client.cancel(bad_id)).to be_failure
        expect(env.client.terminate(bad_id)).to be_failure
      end

      expect { env.client.list(limit: 0) }.to raise_error(ArgumentError)
      expect { env.client.list(limit: 10_000) }.to raise_error(ArgumentError)
      expect { env.client.list(limit: "10") }.to raise_error(ArgumentError)
      expect(env.client.start("order", id: "bad-val", amount: Float::NAN)).to be_failure
    end
  end

  describe "Layer 2: Stateful model parity (Memory Store vs SQL Store) & replay determinism" do
    def run_workload(store:, rng:, steps:)
      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"order" => stateful_workflow},
        activities: {"activities.double" => double_activity},
        store: store,
        start_time: Time.utc(2026, 7, 1, 12, 0, 0)
      )

      wf_ids = Array.new(6) { |i| "wf-model-#{i}" }
      outcomes = Array.new(steps) { |step| run_workload_step(env, wf_ids, rng, step) }
      [outcomes, collect_snapshots(env, wf_ids)]
    end

    def run_workload_step(env, wf_ids, rng, step)
      env.advance_time(1)
      wf_id = wf_ids[rng.rand(wf_ids.length)]
      op, res = dispatch_workload_op(env, wf_id, rng, step)
      outcome =
        if res.failure?
          res.failure.is_a?(Array) ? res.failure.first : res.failure
        elsif op == :describe
          res.value!.status
        else
          :ok
        end
      [op, wf_id, outcome]
    end

    def dispatch_workload_op(env, wf_id, rng, step)
      case rng.rand(6)
      when 0, 1
        [:start, env.start("order", id: wf_id, amount: step, wait_for_approval: rng.rand(2).zero?)]
      when 2
        [:signal, env.signal(wf_id, :approve, by: "op-#{step}")]
      when 3
        [:cancel, env.cancel(wf_id, reason: "step-#{step}")]
      when 4
        [:terminate, env.terminate(wf_id, reason: "term-#{step}")]
      else
        [:describe, env.describe(wf_id)]
      end
    end

    def collect_snapshots(env, wf_ids)
      wf_ids.each_with_object({}) do |wf_id, acc|
        desc = env.describe(wf_id)
        next unless desc.success?

        hist = env.history(wf_id).value!
        replay = Mankai::Workflows::Testing.replay(hist, stateful_workflow)
        expect(replay).to be_success, "Replay failed for #{wf_id}: #{replay.failure.inspect}"

        acc[wf_id] = {
          status: desc.value!.status,
          close_reason: desc.value!.close_reason,
          result: desc.value!.result,
          event_types: hist.map(&:type)
        }
      end
    end

    it "matches Memory and SQL stores across seeded random lifecycle sequences and replays every history", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :workflows, tag: "wf_stateful") do |sandbox|
        steps = inputs.steps(60)
        mem_outcomes, mem_snapshots = run_workload(
          store: Mankai::Workflows::Stores::Memory.new,
          rng: inputs.prng(0x5746),
          steps: steps
        )
        sql_outcomes, sql_snapshots = run_workload(
          store: Mankai::Workflows::SQL::Store.new(db: sandbox.db),
          rng: inputs.prng(0x5746),
          steps: steps
        )

        expect(sql_outcomes).to eq(mem_outcomes)
        expect(sql_snapshots).to eq(mem_snapshots)
      end
    end
  end

  describe "Layer 3: Lock-free IO and callback boundaries" do
    it "never holds Stores::Memory mutex across after_commit callbacks or notification subscribers" do
      store = Mankai::Workflows::Stores::Memory.new
      mutex = store.instance_variable_get(:@mutex)
      bus = Dry::Monitor::Notifications.new(:wf_lockfree)
      callback_checked = false
      notif_checked = false

      store.transaction do
        store.after_commit do
          probes.assert_unlocked(mutex, label: "Stores::Memory @mutex")
          callback_checked = true
        end
      end
      expect(callback_checked).to be(true)

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"order" => stateful_workflow},
        activities: {"activities.double" => double_activity},
        store: store,
        notifications: bus
      )

      bus.subscribe(:"mankai.workflows.workflow.started") do |_evt|
        probes.assert_unlocked(mutex, label: "Stores::Memory @mutex during notification")
        notif_checked = true
      end

      env.start("order", id: "lock-1", amount: 5).value!
      expect(notif_checked).to be(true)
    end
  end

  describe "Layer 4: ProviderSource lazy-boot, late notifications & retry-safety contract" do
    it "boots lazily, picks up late notifications, retries safely, and stops cleanly" do
      probes.assert_no_leaked_threads do
        container = Class.new(Dry::System::Container)
        container.register("workflows.order", stateful_workflow.new)
        container.register("activities.double", double_activity.new)

        container.register_provider(:queue, namespace: true, from: :mankai_jobs, source: :jobs) do
          configure do |config|
            config.backend = :memory
            config.library_jobs = Mankai::Workflows::LIBRARY_JOBS
          end
        end
        container.register_provider(:workflows, from: :mankai_workflows, source: :workflows) do
          configure do |config|
            config.workflows = {"order" => "workflows.order"}
            config.id_delimiter = "way-too-long"
          end
        end

        container.start(:queue)
        source = container.providers[:workflows].source
        source.prepare

        notifications = Dry::Monitor::Notifications.new(:hardening_workflows)
        container.register("notifications", notifications)

        expect { source.start }.to raise_error(Mankai::Workflows::ConfigurationError)
        expect(source.provider_container.key?("workflows")).to be(false)

        source.config.id_delimiter = "_"
        threads_before = Thread.list.to_set
        source.start
        expect(Thread.list.to_set - threads_before).to be_empty
        expect(source.provider_container.key?("workflows")).to be(true)
        expect { notifications.subscribe(:"mankai.workflows.workflow.started") { nil } }.not_to raise_error

        source.stop
        source.stop
      end
    end
  end

  describe "Layer 5: Post-fork safety & non-UTC timezone matrix" do
    def run_in_fork
      reader, writer = IO.pipe
      pid = fork do
        reader.close
        result = yield
        Marshal.dump({ok: true, value: result}, writer)
      rescue Exception => exception # rubocop:disable Lint/RescueException
        Marshal.dump({ok: false, error: "#{exception.class}: #{exception.message}"}, writer)
      ensure
        writer.close
        exit!(0)
      end

      writer.close
      raw = reader.read
      reader.close
      Process.waitpid(pid)

      data = Marshal.load(raw) # rubocop:disable Security/MarshalLoad
      raise "Forked child failed: #{data[:error]}" unless data[:ok]

      data[:value]
    end

    it "resets monotonic ID generator state across Process.fork", if: Process.respond_to?(:fork) do
      ids = Mankai::Workflows::IDs.new
      fixed_time = Time.utc(2026, 8, 1, 0, 0, 0)
      parent_before = ids.generate_run_id(time: fixed_time)

      child_ids = run_in_fork do
        [ids.generate_run_id(time: fixed_time), ids.generate_run_id(time: fixed_time)]
      end
      parent_after = ids.generate_run_id(time: fixed_time)

      expect(child_ids.first).to be < child_ids.last
      expect(parent_before).to be < parent_after
      expect(child_ids).not_to include(parent_before)
    end

    it "round-trips SQL::Store runs safely across Process.fork", :sql, if: Process.respond_to?(:fork) do
      Mankai::Hardening::SQLSandbox.with_database(schema: :workflows, tag: "wf_fork") do |sandbox|
        store = Mankai::Workflows::SQL::Store.new(db: sandbox.db)
        ids = Mankai::Workflows::IDs.new
        now = Time.utc(2026, 8, 1, 10, 0, 0)

        store.create_run(
          run_id: ids.generate_run_id(time: now), workflow_id: "parent-1", type: "order",
          queue: "mankai-workflows", input: {"a" => 1}, started_at: now, execution_deadline: nil
        )
        sandbox.db.disconnect

        child_status = run_in_fork do
          child_id = ids.generate_run_id(time: now + 1)
          store.create_run(
            run_id: child_id, workflow_id: "child-1", type: "order",
            queue: "mankai-workflows", input: {"a" => 2}, started_at: now + 1, execution_deadline: nil
          )
          store.find_latest_run("child-1").status
        end

        expect(child_status).to eq("pending")
        expect(store.find_latest_run("parent-1").workflow_id).to eq("parent-1")
        expect(store.find_latest_run("child-1").workflow_id).to eq("child-1")
      end
    end

    [
      ["America/New_York", nil, nil],
      ["America/New_York", nil, :utc],
      ["America/New_York", :local, nil],
      ["Asia/Tokyo", nil, nil],
      ["Pacific/Auckland", nil, :utc]
    ].each do |tz, db_tz, app_tz|
      it "preserves UTC timestamps under host TZ=#{tz} with Sequel [#{db_tz.inspect}, #{app_tz.inspect}]", :sql do
        probes.with_timezone(tz, database_timezone: db_tz, application_timezone: app_tz) do
          Mankai::Hardening::SQLSandbox.with_database(schema: :workflows, tag: "wf_tz") do |sandbox|
            store = Mankai::Workflows::SQL::Store.new(db: sandbox.db)
            ids = Mankai::Workflows::IDs.new
            base = Time.utc(2026, 8, 15, 18, 30, 0)
            run_id = ids.generate_run_id(time: base)

            store.create_run(
              run_id: run_id, workflow_id: "tz-#{tz}-#{db_tz}-#{app_tz}", type: "order",
              queue: "mankai-workflows", input: {}, started_at: base, execution_deadline: base + 3600
            )
            store.create_timer(run_id: run_id, seq: 1, fire_at: base + 60)
            store.create_activity(
              run_id: run_id, seq: 2, key: "activities.double", queue: "default",
              retry_policy: {}, timeouts: {}, scheduled_at: base
            )
            store.claim_activity_attempt(run_id: run_id, seq: 2, attempt: 1, started_at: base + 1)
            store.record_activity_heartbeat(
              run_id: run_id, seq: 2, attempt: 1, heartbeat_at: base + 10, details: {"row" => 1}
            )
            upd_id = ids.generate_update_id(time: base + 15)
            store.create_or_find_update(
              run_id: run_id, update_id: upd_id, name: "ping",
              request_digest: "e" * 64, data: {}, created_at: base + 15
            )
            store.upsert_search_attributes(
              run_id: run_id,
              attributes: {"due_at" => {"type" => "time", "value" => base + 30}}
            )

            loaded = store.find_run(run_id)
            timer = store.find_timer(run_id: run_id, seq: 1)
            act = store.find_activity(run_id: run_id, seq: 2)
            upd = store.find_update(update_id: upd_id)
            sa = store.load_search_attributes(run_id: run_id)

            expect(loaded.started_at.utc?).to be(true)
            expect((loaded.started_at - base).abs).to be < 1.0
            expect(timer.fire_at.utc?).to be(true)
            expect((timer.fire_at - (base + 60)).abs).to be < 1.0
            expect(act.heartbeat_at.utc?).to be(true)
            expect((act.heartbeat_at - (base + 10)).abs).to be < 1.0
            expect(upd.created_at.utc?).to be(true)
            expect((upd.created_at - (base + 15)).abs).to be < 1.0
            expect(sa["due_at"].utc?).to be(true)
            expect((sa["due_at"] - (base + 30)).abs).to be < 1.0

            continued_id = ids.generate_run_id(time: base + 90)
            continued = store.continue_run_as_new(
              old_run_id: run_id,
              workflow_id: loaded.workflow_id,
              new_run_id: continued_id,
              type: "tz_test",
              queue: "mankai-workflows",
              input: {},
              started_at: base + 90
            )
            expect(continued.search_attributes["due_at"].utc?).to be(true)
            expect((continued.search_attributes["due_at"] - (base + 30)).abs).to be < 1.0

            store.update_run(
              continued_id,
              status: "completed",
              close_reason: "completed",
              closed_at: base + 120,
              updated_at: base + 120
            )
            expect(store.delete_expired_closed_runs(before: base + 80)).to eq(0)
            expect(store.delete_expired_closed_runs(before: base + 180)).to eq(2)
          end
        end
      end
    end
  end

  describe "Layer 6: Phase 2 hardening (async tokens, search fuzzing, lock-free heartbeat, futures replay)" do
    it "never raises on adversarial async completion tokens or search filters (SQL and Memory)", :sql do
      Mankai::Hardening::SQLSandbox.with_database(schema: :workflows, tag: "wf_p2_fuzz") do |sandbox|
        [Mankai::Workflows::Stores::Memory.new, Mankai::Workflows::SQL::Store.new(db: sandbox.db)].each do |store|
          env = Mankai::Workflows::Testing::Environment.new(
            workflows: {"order" => stateful_workflow},
            activities: {"activities.double" => double_activity},
            store: store,
            search_attributes: {"tenant" => :string, "active" => :boolean, "score" => :integer}
          )

          hostile_tokens = [
            *inputs.wrong_types,
            *inputs.invalid_encoding_strings,
            "", " ", "a" * 42, "a" * 129, "a" * 43 + "\x00", "' OR 1=1 --"
          ]
          hostile_tokens.each do |tok|
            expect(env.client.complete_activity(tok, {"ok" => true})).to eq(Dry::Monads::Failure(:invalid_token))
            expect(env.client.fail_activity(tok, "boom")).to eq(Dry::Monads::Failure(:invalid_token))
          end

          hostile_filters = [
            "not-a-hash", 123, [],
            {"undeclared" => "x"},
            {"tenant" => 123},
            {"tenant" => "a\x00b"},
            {"active" => "true"},
            {"active" => 1..2},
            {"score" => "NaN"}
          ]
          hostile_filters.each do |where|
            expect(env.client.list(where: where)).to be_failure
          end

          # SQL injection string in declared string filter is safely bound, returning empty page without error
          safe_res = env.client.list(where: {"tenant" => "'; DROP TABLE workflow_runs; --"})
          expect(safe_res).to be_success
          expect(safe_res.value!.items).to eq([])
        end
      end
    end

    it "never holds ActivityContext mutex across heartbeat store I/O" do
      called = false
      mutex_owned = false
      hb_act = Class.new(Mankai::Workflows::Activity) do
        def call
          heartbeat({"row" => 10})
          "ok"
        end
      end
      wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          activity!("activities.hb")
        end
      end

      base_store = Mankai::Workflows::Stores::Memory.new
      probe_store = Class.new(SimpleDelegator) do
        define_method(:record_activity_heartbeat) do |**kwargs|
          called = true
          ctx = Mankai::Workflows::ActivityContext.current!
          mutex_owned = true if ctx.instance_variable_get(:@mutex).owned?
          __getobj__.record_activity_heartbeat(**kwargs)
        end
      end.new(base_store)

      env = Mankai::Workflows::Testing::Environment.new(
        workflows: {"hb" => wf},
        activities: {"activities.hb" => hb_act},
        store: probe_store
      )
      env.start("hb", id: "hb-probe-1").value!
      expect(called).to be(true)
      expect(mutex_owned).to be(false)
      expect(env.describe("hb-probe-1").value!.result).to eq("ok")
    end

    it "replays concurrent futures deterministically across seeded random interleavings" do
      fan_wf = Class.new(Mankai::Workflows::Workflow) do
        def run
          f1 = async { activity!("activities.double", amount: 1) }
          f2 = async { activity!("activities.double", amount: 2) }
          f3 = async { activity!("activities.double", amount: 3) }
          {"vals" => wait_all(f1, f2, f3)}
        end
      end

      rng = inputs.prng(0xF070)
      15.times do |i|
        store = Mankai::Workflows::Stores::Memory.new
        queue = []
        dispatcher = Mankai::Workflows::Engine::Dispatcher.new(
          enqueuer: lambda do |job_key, args, **|
            queue << [job_key.to_s, args]
            Dry::Monads::Success(true)
          end
        )
        registry = Mankai::Workflows::Registry.new(
          workflows: {"fan" => "workflows.fan"},
          container: {"workflows.fan" => fan_wf.new, "activities.double" => double_activity.new}
        )
        executor = Mankai::Workflows::Engine::Executor.new(store: store, registry: registry, dispatcher: dispatcher)
        client = Mankai::Workflows::Client.new(executor: executor)
        client.start("fan", id: "hard-fan-#{i}").value!

        until queue.empty?
          job_key, args = queue.delete_at(rng.rand(queue.length))
          if job_key == "mankai.workflows.task"
            executor.run_workflow_task(workflow_id: args[:workflow_id], run_id: args[:run_id])
          elsif job_key == "mankai.workflows.activity_task"
            executor.execute_activity_attempt(
              workflow_id: args[:workflow_id], run_id: args[:run_id],
              seq: args[:seq], attempt: args[:attempt], input: args[:input] || {}
            )
          end
        end

        expect(client.describe("hard-fan-#{i}").value!.result).to eq({"vals" => [2, 4, 6]})
        expect(Mankai::Workflows::Testing.replay(client.history("hard-fan-#{i}").value!, fan_wf)).to be_success
      end
    end
  end
end
