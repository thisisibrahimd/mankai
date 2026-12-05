# frozen_string_literal: true

# The messages table for mankai-sockets-sql. This migration is yours: adapt it as needed.
#
# It is idempotent: an existing table is left alone, so running it twice does no harm.
ROM::SQL.migration do
  up do
    create_table? :sockets_messages do
      primary_key :id, type: :Bignum
      # First 8 bytes of the stream name's SHA-256 digest, as a signed integer.
      Bignum :stream_hash, null: false
      String :stream, size: 255, null: false
      # TEXT holds up to 65,535 bytes on MySQL and MariaDB.
      String :payload, text: true, null: false
      Time :created_at, null: false

      index [:stream_hash, :id]
    end
  end

  down do
    drop_table? :sockets_messages
  end
end
