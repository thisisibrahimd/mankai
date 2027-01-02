# frozen_string_literal: true

require "digest"
require "fileutils"
require "securerandom"

module Mankai
  class Cache
    module Stores
      # Keeps one file per entry under a directory, shared by every process on the machine and
      # kept across restarts.
      #
      # A key's file is named by its SHA-256 digest, in two levels of subdirectories so no
      # directory grows huge: `<path>/ab/cd/abcd...`. Each file starts with the entry's expiry,
      # so #cleanup can delete expired files without decoding them.
      #
      # Writes go to a temporary file that is then renamed, so readers never see half an entry.
      # #update (used by increment) holds a lock file next to the entry while it works.
      #
      # Nothing is deleted until it is overwritten or #cleanup runs: run Cache#cleanup from a
      # recurring job if keys come and go.
      #
      # @api public
      # @since 0.1.0
      class File
        include Store

        # @api private
        # @since 0.1.0
        EXPIRY = "G"
        # @api private
        # @since 0.1.0
        EXPIRY_SIZE = 8
        # @api private
        # @since 0.2.0
        NO_EXPIRY = Float::INFINITY
        # @api private
        # @since 0.1.0
        ENTRY_NAME = /\A\h{64}\z/
        # @api private
        # @since 0.1.0
        LEVEL_NAME = /\A\h{2}\z/
        # Temporary and lock files older than this are left over from a crash.
        #
        # @api private
        # @since 0.1.0
        LEFTOVER_AGE = 3600

        # @api public
        # @since 0.1.0
        attr_reader :path

        # @param path [String, Pathname] the directory; created when needed
        #
        # @api public
        # @since 0.1.0
        def initialize(path:)
          @path = ::File.expand_path(path.to_s)
        end

        # @api public
        # @since 0.1.0
        def read(key)
          data = ::File.binread(entry_path(key))
          data.byteslice(EXPIRY_SIZE..) if data.bytesize >= EXPIRY_SIZE
        rescue Errno::ENOENT
          nil
        end

        # @api public
        # @since 0.1.0
        def write(key, data, expires_at:)
          header_expiry = encode_expiry(expires_at)
          file = entry_path(key)
          FileUtils.mkdir_p(::File.dirname(file))
          atomic_write(file, [header_expiry].pack(EXPIRY) + data.b)
          true
        end

        # @api public
        # @since 0.1.0
        def delete(key)
          ::File.delete(entry_path(key))
          true
        rescue Errno::ENOENT
          false
        end

        # @api public
        # @since 0.1.0
        def update(key)
          file = entry_path(key)
          FileUtils.mkdir_p(::File.dirname(file))
          locked("#{file}.lock") do
            data, expires_at = yield(read(key))
            write(key, data, expires_at: expires_at)
          end
        end

        # Deletes every entry under the directory (only the store's own subdirectories).
        #
        # @api public
        # @since 0.1.0
        def clear
          levels.each { |dir| FileUtils.rm_rf(dir) }
          true
        end

        # Deletes expired entries, and temporary and lock files left over from crashes.
        #
        # @return [Integer] how many entries were deleted
        #
        # @api public
        # @since 0.1.0
        def cleanup(now)
          deleted = 0
          levels.each do |dir|
            Dir.glob(::File.join(dir, "*", "*")).each do |file|
              name = ::File.basename(file)
              if name.match?(ENTRY_NAME)
                deleted += 1 if expired?(file, now) && remove(file)
              elsif leftover?(file, now)
                remove(file)
              end
            end
          end
          deleted
        end

        private

        # @api private
        # @since 0.1.0
        def entry_path(key)
          digest = Digest::SHA256.hexdigest(key)
          ::File.join(path, digest[0, 2], digest[2, 2], digest)
        end

        # Runs the block holding an exclusive lock on the lock file. #cleanup may delete a lock file
        # between another process opening it and locking it; that lock then guards nothing, so
        # lock the file now at the path instead.
        #
        # @api private
        # @since 0.1.0
        def locked(path)
          loop do
            ::File.open(path, ::File::RDWR | ::File::CREAT, 0o644) do |lock|
              lock.flock(::File::LOCK_EX)
              return yield if current?(lock, path)
            end
          end
        end

        # @api private
        # @since 0.1.0
        def current?(lock, path)
          ::File.identical?(lock, path)
        rescue SystemCallError
          false
        end

        # @api private
        # @since 0.1.0
        def atomic_write(file, contents)
          temp = "#{file}.#{SecureRandom.hex(6)}.tmp"
          ::File.binwrite(temp, contents)
          ::File.rename(temp, file)
        ensure
          ::File.delete(temp) if temp && ::File.exist?(temp)
        end

        # @api private
        # @since 0.1.0
        def levels
          return [] unless Dir.exist?(path)

          Dir.children(path).select { |name| name.match?(LEVEL_NAME) }.map { |name| ::File.join(path, name) }
        end

        # @api private
        # @since 0.2.0
        def encode_expiry(expires_at)
          return NO_EXPIRY if expires_at.nil?

          float = finite_float(expires_at)
          return float unless float.nil?

          raise ArgumentError, "expires_at must be a finite real Numeric or nil, got #{expires_at.inspect}"
        end

        # @api private
        # @since 0.2.0
        def finite_float(value)
          return unless value.is_a?(Numeric) && value.real? && value.respond_to?(:to_f)

          float = value.to_f
          float if float.is_a?(Float) && float.finite?
        rescue StandardError
          nil
        end

        # @api private
        # @since 0.1.0
        def expired?(file, now)
          header = ::File.binread(file, EXPIRY_SIZE)
          return false unless header&.bytesize == EXPIRY_SIZE

          expires_at = header.unpack1(EXPIRY)
          expires_at.finite? && expires_at <= now
        rescue Errno::ENOENT
          false
        end

        # A temporary file, or a lock file whose entry is gone, untouched for an hour.
        #
        # @api private
        # @since 0.1.0
        def leftover?(file, now)
          return false if file.end_with?(".lock") && ::File.exist?(file.delete_suffix(".lock"))

          ::File.mtime(file).to_f < now - LEFTOVER_AGE
        rescue Errno::ENOENT
          false
        end

        # @api private
        # @since 0.1.0
        def remove(file)
          ::File.delete(file)
          true
        rescue Errno::ENOENT
          false
        end
      end
    end
  end
end
