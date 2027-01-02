# frozen_string_literal: true

require "stringio"

RSpec.describe Mankai::Sockets::SQL do
  let(:logger) do
    Object.new.tap do |obj|
      messages = []
      obj.define_singleton_method(:messages) { messages }
      obj.define_singleton_method(:warn) { |message| messages << message }
      obj.define_singleton_method(:info) { |_message| }
    end
  end
  let(:context) do
    Mankai::Sockets::Context.new(
      container: container,
      instrumenter: Mankai::Sockets::Instrumenter::NULL,
      logger: logger,
      clock: -> { Time.now.utc },
      executor_threads: 4
    )
  end
  let(:container) do
    Object.new.tap do |obj|
      obj.define_singleton_method(:key?) { |key| key == "db.gateway" }
      obj.define_singleton_method(:[]) { |_key| DB }
    end
  end

  it "builds a backend from a Sequel database, a container key or a gateway" do
    [DB, "db.gateway", Object.new.tap { |obj| obj.define_singleton_method(:connection) { DB } }].each do |gateway|
      backend = described_class.backend(gateway: gateway).call(context)
      expect(backend).to be_a(Mankai::Sockets::SQL::Backend)
      backend.stop
    end
  end

  it "accepts options and validates them" do
    backend = described_class.backend(gateway: DB, polling_interval: 0.5, trim: :inline).call(context)
    expect(backend.options).to include(polling_interval: 0.5, trim: :inline)
    backend.stop
    expect { described_class.backend(gateway: DB, nope: 1).call(context) }
      .to raise_error(Mankai::Sockets::ConfigurationError)
  end

  it "warns about a SQLite connection without a busy handler" do
    plain = Sequel.connect("sqlite::memory:")
    described_class.backend(gateway: plain).call(context).stop
    expect(logger.messages.join).to include("[mankai-sockets] SQLite")
  ensure
    plain&.disconnect
  end

  it "warns when the app pool is smaller than the executor needs" do
    small = Sequel.connect("sqlite::memory:", max_connections: 1)
    described_class.backend(gateway: small).call(context).stop
    expect(logger.messages.join).to include("pool size")
  ensure
    small&.disconnect
  end

  it "raises ConfigurationError when a gateway container key is missing or empty" do
    dry_container = Class.new(Dry::System::Container)
    missing_context = Mankai::Sockets::Context.new(
      container: dry_container,
      instrumenter: Mankai::Sockets::Instrumenter::NULL,
      logger: logger,
      clock: -> { Time.now.utc },
      executor_threads: 4
    )

    ["db.missing", "", ".", "db.\xff".dup.force_encoding("UTF-8"), "db.gateway".encode("UTF-16BE")].each do |bad_key|
      expect { described_class.backend(gateway: bad_key).call(missing_context) }
        .to raise_error(Mankai::Sockets::ConfigurationError)
    end

    nil_container_context = Mankai::Sockets::Context.new(
      container: nil,
      instrumenter: Mankai::Sockets::Instrumenter::NULL,
      logger: logger,
      clock: -> { Time.now.utc },
      executor_threads: 4
    )
    expect { described_class.backend(gateway: "db.gateway").call(nil_container_context) }
      .to raise_error(Mankai::Sockets::ConfigurationError)

    key_error_container = Object.new
    key_error_container.define_singleton_method(:[]) { |key| raise Dry::Core::Container::KeyError, "missing #{key}" }
    key_error_context = Mankai::Sockets::Context.new(
      container: key_error_container,
      instrumenter: Mankai::Sockets::Instrumenter::NULL,
      logger: logger,
      clock: -> { Time.now.utc },
      executor_threads: 4
    )
    expect { described_class.backend(gateway: "db.missing").call(key_error_context) }
      .to raise_error(Mankai::Sockets::ConfigurationError, /not registered/)
  end
end
