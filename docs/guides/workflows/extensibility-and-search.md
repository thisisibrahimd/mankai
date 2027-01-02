# Extend workflows and filter with search attributes

Emit custom notifications from workflow code, encrypt or compress stored payloads with a codec,
propagate metadata through interceptors, and filter runs by declared search attributes.

## Emit custom notifications from workflow code

Call `notify(name, payload)` inside workflow code to publish a domain event on the pre-registered
`mankai.workflows.custom` notification channel after the current workflow task commits. Replays
never publish the notification a second time:

```ruby
notify("order.paid", {"order_id" => order_id, "currency" => "USD"})
```

Subscribe in a provider or initializer (using the container's logger):

```ruby
logger = Hanami.app["logger"]

Hanami.app["notifications"].subscribe(:"mankai.workflows.custom") do |event|
  logger.info(
    "workflow custom event",
    name: event[:name],
    workflow_id: event[:workflow_id],
    run_id: event[:run_id],
    payload: event[:payload]
  )
end
```

Never include secrets, tokens, or credentials in `payload`.

## Encrypt or compress payloads with a codec

Configure a stateless, thread-safe Ruby object implementing `#encode(bytes)` and `#decode(bytes)`
on `config.codec`. Every stored payload (inputs, results, memo, signal/update data, heartbeat
details, and history event data) is encoded before writing and decoded after reading. Any error
raised by the codec is wrapped in `Mankai::Workflows::CodecError` preserving `cause`.

Read encryption keys from `Hanami::Settings` (`target["settings"]`), never directly from `ENV`:

```ruby
# config/providers/workflows.rb
require "openssl"
require "base64"
require "mankai/workflows"
require "mankai/workflows/sql"

class AesGcmCodec
  def initialize(key)
    @key = key.b.freeze
  end

  def encode(plaintext)
    cipher = OpenSSL::Cipher.new("aes-256-gcm").encrypt
    cipher.key = @key
    iv = cipher.random_iv
    ciphertext = cipher.update(plaintext) + cipher.final
    Base64.strict_encode64(iv + cipher.auth_tag + ciphertext)
  end

  def decode(encoded)
    raw = Base64.strict_decode64(encoded)
    iv = raw.byteslice(0, 12)
    tag = raw.byteslice(12, 16)
    ciphertext = raw.byteslice(28..-1)

    decipher = OpenSSL::Cipher.new("aes-256-gcm").decrypt
    decipher.key = @key
    decipher.iv = iv
    decipher.auth_tag = tag
    decipher.update(ciphertext) + decipher.final
  end
end

Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
  configure do |config|
    key = Base64.strict_decode64(target["settings"].workflow_encryption_key)
    config.codec = AesGcmCodec.new(key)
    config.workflows = {"order" => "workflows.order"}
  end
end
```

If you build a compressing codec with `Zlib`, Base64-encode the compressed bytes for UTF-8 `TEXT`
columns and always bound the inflated output size chunk by chunk to guard against decompression
bombs:

```ruby
require "base64"
require "zlib"

class BoundedZlibCodec
  MAX_BYTES = 1_048_576 # 1 MiB

  def encode(bytes)
    Base64.strict_encode64(Zlib::Deflate.deflate(bytes))
  end

  def decode(encoded)
    compressed = Base64.strict_decode64(encoded)
    inflater = Zlib::Inflate.new
    out = String.new(encoding: Encoding::BINARY)
    inflater.inflate(compressed) do |chunk|
      out << chunk
      raise Zlib::DataError, "Inflated payload exceeds #{MAX_BYTES} bytes" if out.bytesize > MAX_BYTES
    end
    out << inflater.finish
    raise Zlib::DataError, "Inflated payload exceeds #{MAX_BYTES} bytes" if out.bytesize > MAX_BYTES
    out.force_encoding(Encoding::UTF_8)
  ensure
    inflater&.close
  end
end
```

## Propagate context with interceptors

Configure ordered, stateless, thread-safe interceptors (`call(context) { |ctx| ... }`) around
client calls, workflow tasks, and activity attempts. Each interceptor receives an immutable
`Mankai::Workflows::InterceptorContext` (`Data.define`) and may derive a new context with
`ctx.with(metadata: ...)` without altering recorded workflow history:

```ruby
request_id_client_interceptor = lambda do |ctx, &blk|
  meta = ctx.metadata.merge("request_id" => Thread.current[:request_id])
  blk.call(ctx.with(metadata: meta))
end

Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
  configure do |config|
    logger = target["logger"]
    activity_log_interceptor = lambda do |ctx, &blk|
      logger.info("activity", key: ctx.activity_key, request_id: ctx.metadata["request_id"])
      blk.call(ctx)
    end

    config.client_interceptors = [request_id_client_interceptor]
    config.activity_interceptors = [activity_log_interceptor]
  end
end
```

## Attach memo and filter with search attributes

- **Memo** (`memo:` on `start` / `signal_with_start`) stores unindexed JSON-safe metadata alongside
  the run, encoded by `config.codec` and readable via `info.memo` and `describe`.
- **Search attributes** must be declared up front in `config.search_attributes` with explicit types
  (`:string`, `:integer`, `:time`, or `:boolean`):

```ruby
Hanami.app.register_provider(:workflows, from: :mankai_workflows) do
  configure do |config|
    config.workflows = {"order" => "workflows.order"}
    config.search_attributes = {
      "customer_id" => :string,
      "amount_cents" => :integer,
      "priority" => :boolean,
      "due_at" => :time
    }
  end
end
```

Set search attributes at start or update them durably inside workflow code with
`upsert_search_attributes` (pass `nil` to remove an attribute):

```ruby
workflows.start(
  "order",
  id: "order-42",
  memo: {"source" => "checkout"},
  search_attributes: {"customer_id" => "cust_1", "priority" => false, "amount_cents" => 2500}
)

# Filter runs using equality and Ruby ranges (including false and UTC Time ranges):
workflows.list(where: {"priority" => false, "amount_cents" => 1000..5000})
```

!!! note "Search attributes are indexed in plaintext"
    `workflow_search` stores typed search attribute values unencoded so SQL queries can filter and
    range-scan them directly. Store sensitive metadata in `memo` (encoded by `config.codec`) rather
    than in search attributes.
