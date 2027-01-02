# frozen_string_literal: true

require "digest"
require "fileutils"
require "pathname"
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
        # Temporary and lock files older than this are left over from a crash.
        #
        # @api private
        # @since 0.1.0
        LEFTOVER_AGE = 3600

        # Low-level file locking, path validation, and atomic write helpers.
        #
        # @api private
        # @since 0.2.0
        module EntryIO
          # @api private
          # @since 0.2.0
          WRITE_ATTEMPTS = 3
          # @api private
          # @since 0.2.0
          LOCK_ATTEMPTS = 16
          # @api private
          # @since 0.2.0
          FILE_MODE = 0o600
          # @api private
          # @since 0.2.0
          TEMP_FLAGS = ::File::WRONLY | ::File::CREAT | ::File::EXCL | ::File::BINARY

          module_function

          # @api private
          # @since 0.2.0
          def validate_path(value)
            label = value.inspect
            raw = value.is_a?(Pathname) ? value.to_s : value
            unless valid_path_string?(raw)
              raise ConfigurationError, "path must be a valid String or Pathname, got #{label}"
            end
            if raw.include?("\0") || raw.strip.empty?
              raise ConfigurationError, "path must be a non-empty path without NUL bytes, got #{label}"
            end

            ::File.expand_path(raw).freeze
          rescue ArgumentError, Encoding::CompatibilityError => exception
            raise ConfigurationError, "invalid file cache path #{label}: #{exception.message}"
          end

          # @api private
          # @since 0.2.0
          def valid_path_string?(raw)
            return false unless raw.is_a?(String) && raw.encoding.ascii_compatible? && raw.valid_encoding?
            return false if raw.encoding == Encoding::BINARY && !raw.ascii_only?

            true
          end

          # @api private
          # @since 0.2.0
          def entry_path(root, key)
            digest = Digest::SHA256.hexdigest(key)
            ::File.join(root, digest[0, 2], digest[2, 2], digest)
          end

          # @api private
          # @since 0.2.0
          def read_payload(file)
            data = ::File.binread(file)
            data.byteslice(EXPIRY_SIZE..) if data.bytesize >= EXPIRY_SIZE
          rescue Errno::ENOENT
            nil
          end

          # Runs the block holding an exclusive lock on the lock file. #cleanup or #clear may delete
          # a lock file or its parent directory between another process opening it and locking it;
          # that lock then guards nothing, so recreate the directory and lock the file now at the
          # path instead.
          #
          # @api private
          # @since 0.2.0
          def locked(lock_path)
            lock = acquire_lock(lock_path)
            begin
              yield
            ensure
              lock.close unless lock.closed?
            end
          end

          # @api private
          # @since 0.2.0
          def acquire_lock(lock_path)
            dir = ::File.dirname(lock_path)
            attempts = 0
            loop do
              attempts += 1
              lock = open_and_flock(dir, lock_path)
              return lock if lock

              if attempts >= LOCK_ATTEMPTS
                raise Errno::ENOENT, "could not acquire lock file #{lock_path} after #{attempts} attempts"
              end
            rescue Errno::ENOENT
              raise if attempts >= LOCK_ATTEMPTS
            end
          end

          # @api private
          # @since 0.2.0
          def open_and_flock(dir, lock_path)
            FileUtils.mkdir_p(dir)
            lock = ::File.open(lock_path, ::File::RDWR | ::File::CREAT, FILE_MODE)
            lock.flock(::File::LOCK_EX)
            return lock if current?(lock, lock_path)

            lock.close
            nil
          rescue StandardError
            lock&.close
            raise
          end

          # @api private
          # @since 0.2.0
          def current?(lock, lock_path)
            ::File.identical?(lock, lock_path)
          rescue SystemCallError
            false
          end

          # @api private
          # @since 0.2.0
          def atomic_write(file, contents)
            dir = ::File.dirname(file)
            1.upto(WRITE_ATTEMPTS) do |attempt|
              return write_temp_and_rename(dir, file, contents)
            rescue Errno::ENOENT
              raise if attempt >= WRITE_ATTEMPTS
            end
          end

          # @api private
          # @since 0.2.0
          def write_temp_and_rename(dir, file, contents)
            FileUtils.mkdir_p(dir)
            temp = "#{file}.#{SecureRandom.hex(6)}.tmp"
            ::File.open(temp, TEMP_FLAGS, FILE_MODE) { |io| io.write(contents) }
            ::File.rename(temp, file)
            temp = nil
          ensure
            remove(temp) if temp
          end

          # @api private
          # @since 0.2.0
          def remove(file)
            ::File.delete(file)
            true
          rescue Errno::ENOENT
            false
          end
        end

        # Walks cache directory levels for #clear and #cleanup without following symlinks.
        #
        # @api private
        # @since 0.2.0
        class DirectoryWalker
          # @api private
          # @since 0.1.0
          ENTRY_NAME = /\A\h{64}\z/
          # @api private
          # @since 0.1.0
          LEVEL_NAME = /\A\h{2}\z/

          # @api private
          # @since 0.2.0
          def initialize(path)
            @path = path
          end

          # @api private
          # @since 0.2.0
          def clear
            all_levels.each { |dir| FileUtils.rm_rf(dir) }
            true
          end

          # @api private
          # @since 0.2.0
          def cleanup(now)
            real_levels.sum { |dir| cleanup_level(dir, now) }
          end

          # @api private
          # @since 0.2.0
          def self.real_directory?(candidate)
            ::File.lstat(candidate).directory?
          rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES
            false
          end

          # @api private
          # @since 0.2.0
          def self.expired?(file, now)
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
          # @since 0.2.0
          def self.leftover?(file, now)
            return false if file.end_with?(".lock") && ::File.exist?(file.delete_suffix(".lock"))

            ::File.mtime(file).to_f < now - LEFTOVER_AGE
          rescue Errno::ENOENT
            false
          end

          private

          # @api private
          # @since 0.2.0
          def all_levels
            return [] unless Dir.exist?(@path)

            Dir.children(@path).filter_map { |name| ::File.join(@path, name) if name.match?(LEVEL_NAME) }
          rescue Errno::ENOENT, Errno::ENOTDIR
            []
          end

          # @api private
          # @since 0.2.0
          def real_levels
            all_levels.select { |dir| self.class.real_directory?(dir) }
          end

          # @api private
          # @since 0.2.0
          def cleanup_level(dir, now)
            subdirectories(dir).sum { |subdir| cleanup_subdir(subdir, now) }
          end

          # @api private
          # @since 0.2.0
          def cleanup_subdir(subdir, now)
            deleted = 0
            Dir.children(subdir).each do |name|
              file = ::File.join(subdir, name)
              deleted += 1 if cleanup_file(file, name, now)
            end
            deleted
          rescue Errno::ENOENT, Errno::ENOTDIR
            deleted
          end

          # @api private
          # @since 0.2.0
          def cleanup_file(file, name, now)
            if name.match?(ENTRY_NAME)
              self.class.expired?(file, now) && EntryIO.remove(file)
            elsif self.class.leftover?(file, now)
              EntryIO.remove(file)
              false
            else
              false
            end
          end

          # @api private
          # @since 0.2.0
          def subdirectories(dir)
            Dir.children(dir).filter_map do |name|
              next unless name.match?(LEVEL_NAME)

              child = ::File.join(dir, name)
              child if self.class.real_directory?(child)
            end
          rescue Errno::ENOENT, Errno::ENOTDIR
            []
          end
        end

        # @api public
        # @since 0.1.0
        attr_reader :path

        # @param path [String, Pathname] the directory; created when needed
        #
        # @api public
        # @since 0.1.0
        def initialize(path:)
          @path = EntryIO.validate_path(path)
        end

        # @api public
        # @since 0.1.0
        def read(key)
          EntryIO.read_payload(EntryIO.entry_path(path, key))
        end

        # @api public
        # @since 0.1.0
        def write(key, data, expires_at:)
          header_expiry = Entry.coerce_expiry(expires_at) || NO_EXPIRY
          file = EntryIO.entry_path(path, key)
          EntryIO.atomic_write(file, [header_expiry].pack(EXPIRY) + data.b)
          true
        end

        # @api public
        # @since 0.1.0
        def delete(key)
          ::File.delete(EntryIO.entry_path(path, key))
          true
        rescue Errno::ENOENT
          false
        end

        # @api public
        # @since 0.1.0
        def update(key)
          file = EntryIO.entry_path(path, key)
          EntryIO.locked("#{file}.lock") do
            data, expires_at = yield(read(key))
            write(key, data, expires_at: expires_at)
          end
        end

        # Deletes every entry under the directory (only the store's own subdirectories).
        #
        # @api public
        # @since 0.1.0
        def clear
          DirectoryWalker.new(path).clear
        end

        # Deletes expired entries, and temporary and lock files left over from crashes.
        #
        # @return [Integer] how many entries were deleted
        #
        # @api public
        # @since 0.1.0
        def cleanup(now)
          DirectoryWalker.new(path).cleanup(now)
        end
      end
    end
  end
end
