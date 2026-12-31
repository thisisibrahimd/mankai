# frozen_string_literal: true

module Mankai
  class Cache
    module Testing
      # Minitest contract tests for the Mankai::Cache::Store interface.
      #
      #   require "mankai/cache/testing/store_contract"
      #
      #   class MyStoreTest < Minitest::Test
      #     include Mankai::Cache::Testing::StoreContract
      #
      #     def cache_store
      #       @cache_store ||= MyStore.new
      #     end
      #   end
      #
      # Override `supports_cleanup?` to return `false` for stores whose cleanup does not delete
      # entries by their expiry time.
      #
      # @api public
      # @since 0.2.0
      module StoreContract
        # @api public
        # @since 0.2.0
        def supports_cleanup?
          true
        end

        # @api public
        # @since 0.2.0
        def test_store_writes_and_reads_entries
          assert_nil cache_store.read("a")
          assert_equal true, cache_store.write("a", "one".b, expires_at: nil)
          assert_equal "one".b, cache_store.read("a")

          cache_store.write("a", "two".b, expires_at: nil)
          assert_equal "two".b, cache_store.read("a")
        end

        # @api public
        # @since 0.2.0
        def test_store_deletes_entries
          cache_store.write("a", "one".b, expires_at: nil)
          assert_equal true, cache_store.delete("a")
          assert_equal false, cache_store.delete("a")
          assert_nil cache_store.read("a")
        end

        # @api public
        # @since 0.2.0
        def test_store_keeps_binary_data_intact
          data = (0..255).map(&:chr).join.b
          cache_store.write("bin", data, expires_at: nil)
          assert_equal data, cache_store.read("bin")
        end

        # @api public
        # @since 0.2.0
        def test_store_reads_writes_and_deletes_multi
          cache_store.write_multi({"a" => "1", "b" => "2"}, expires_at: nil)
          assert_equal({"a" => "1", "b" => "2"}, cache_store.read_multi(%w[a b c]))
          assert_equal 1, cache_store.delete_multi(%w[a c])
          assert_equal({"b" => "2"}, cache_store.read_multi(%w[a b]))
        end

        # @api public
        # @since 0.2.0
        def test_store_updates_atomically
          cache_store.update("counter") do |data|
            assert_nil data
            ["1", nil]
          end
          cache_store.update("counter") { |data| [(Integer(data) + 1).to_s, nil] }
          assert_equal "2", cache_store.read("counter")
        end

        # @api public
        # @since 0.2.0
        def test_store_clears_all_entries
          cache_store.write("a", "1", expires_at: nil)
          cache_store.clear
          assert_nil cache_store.read("a")
        end

        # @api public
        # @since 0.2.0
        def test_store_cleanup_deletes_expired_entries
          return unless supports_cleanup?

          now = Time.now.to_f
          cache_store.write("old", "1", expires_at: now - 1)
          cache_store.write("new", "2", expires_at: now + 60)
          cache_store.write("forever", "3", expires_at: nil)
          cache_store.cleanup(now)

          assert_nil cache_store.read("old")
          assert_equal "2", cache_store.read("new")
          assert_equal "3", cache_store.read("forever")
        end
      end
    end
  end
end
