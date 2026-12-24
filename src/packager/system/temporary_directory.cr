require "file_utils"
require "random/secure"

module Packager
  # :nodoc:
  #
  # Private directories for the time of a run.
  module TemporaryDirectory
    ATTEMPTS = 5
    PAUSE    = 100.milliseconds

    # Creates a directory that only the current user can open.
    def self.create(prefix : String) : String
      path = File.join(File.realpath(Dir.tempdir), "#{prefix}-#{Process.pid}-#{Random::Secure.hex(8)}")
      Dir.mkdir(path, 0o700)
      path
    end

    # Deletes *path* with its contents, and reports to *stderr* if that fails.
    def self.remove(path : String, stderr : IO = STDERR) : Nil
      ATTEMPTS.times do |attempt|
        # A process that is just ending may still add files.
        sleep(PAUSE) if attempt > 0
        unlock(path)
        FileUtils.rm_rf(path)
        return unless File.info?(path, follow_symlinks: false)
      end
      stderr.puts("packager: could not remove #{path}")
    rescue ex : IO::Error
      stderr.puts("packager: could not remove #{path}: #{ex.message}")
    end

    # Makes read-only directories writable, because their entries cannot be
    # deleted otherwise. Links are not followed.
    private def self.unlock(path : String) : Nil
      return unless info = File.info?(path, follow_symlinks: false)
      return unless info.type.directory?
      File.chmod(path, 0o700) unless info.permissions.value & 0o700 == 0o700
      Dir.each_child(path) { |name| unlock(File.join(path, name)) }
    rescue File::Error
      # Deleting reports what cannot be changed.
    end
  end
end
