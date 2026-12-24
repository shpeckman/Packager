require "digest/sha256"
require "random/secure"
require "./cancellation"
require "./checksum"
require "./command"
require "./error"
require "./git"
require "./matrix"
require "./temporary_directory"
require "./workflow"

module Packager
  # Keeps directories of clean runs for later clean runs of the same project.
  #
  # An entry never changes after it is stored. Everybody who reads or adds
  # entries holds a shared lock; deleting them takes the exclusive one.
  #
  # :nodoc:
  class CacheStore
    # Raised when an entry exists but could not be copied into the project.
    class Damaged < Error
    end

    # Part of every key, so that a new layout never reads old entries.
    FORMAT = "1"
    LOCK   = "lock"
    # Starts the names of directories that are not, or no longer, an entry.
    STAGING = "staging-"
    ENTRY   = /\A([0-9a-f]{16})-[0-9a-f]{64}\z/

    # Entries that no run has used for this long are deleted.
    UNUSED_LIMIT = 30.days
    # Number of entries to keep for one workflow and matrix combination.
    KEPT = 3

    # Returns the directory that holds the entries of the current user.
    def self.root : String
      base = ENV["XDG_CACHE_HOME"]?
      unless base && base.starts_with?('/')
        home = ENV["HOME"]?
        raise Error.new("neither XDG_CACHE_HOME nor HOME names a directory") unless home && home.starts_with?('/')
        base = File.join(home, ".cache")
      end
      File.join(base, "packager", "workflows")
    end

    # Holds the shared lock during the block.
    def self.share(root : String, & : -> T) : T forall T
      Dir.mkdir_p(root, 0o700)
      File.open(File.join(root, LOCK), "a", 0o600) do |file|
        file.flock_shared
        yield
      end
    end

    # *project* is the directory of the project inside a clean checkout.
    def initialize(@project : String, @stderr : IO)
    end

    # Returns the entry for the current contents of the key files.
    #
    # Raises `Error` when the project does not fit the declaration in *cache*.
    def entry(workflow : String, leg : Matrix::Leg, cache : Workflow::Cache) : Entry
      cache.directories.each { |directory| reject_committed!(directory) }
      group = digest([FORMAT] + identity + [workflow] + leg.to_a.sort.flat_map(&.to_a))[0, 16]
      parts = [group, machine, cache.directories.size.to_s] + cache.directories
      cache.key.each { |path| parts << path << checksum(path) }
      Entry.new(@project, "#{group}-#{digest(parts)}", cache.directories, @stderr)
    end

    # Restoring over committed files would test something else than the commit.
    private def reject_committed!(directory : String) : Nil
      return if Git.run(@project, "--literal-pathspecs", "ls-files", "-z", "--", directory).empty?
      raise Error.new("directory #{directory} contains committed files")
    end

    private def checksum(path : String) : String
      file = File.join(@project, path)
      raise Error.new("key file #{path} does not exist") unless File.file?(file)
      Checksum.file(file)
    rescue ex : IO::Error
      raise Error.new("could not read the key file #{path}: #{ex.message}")
    end

    # The checkout has a new path in every run, its repository has not.
    private def identity : Array(String)
      common = Git.run(@project, "rev-parse", "--git-common-dir").chomp
      prefix = Git.run(@project, "rev-parse", "--show-prefix").chomp
      [File.realpath(File.expand_path(common, @project)), prefix]
    end

    private def machine : String
      Command.run!("uname", ["-m"]).strip
    end

    # The sizes keep lists with different boundaries apart.
    private def digest(parts : Array(String)) : String
      Digest::SHA256.hexdigest(parts.join { |part| "#{part.bytesize}:#{part}" })
    end

    # The stored directories for one key.
    class Entry
      @replace = false

      def initialize(@project : String, @name : String, @directories : Array(String), @stderr : IO)
      end

      # Copies the stored directories into the project and returns whether there were any.
      #
      # Keeps directories that exist already. Raises `Damaged` when copying
      # failed; the project is then as before and `#save` replaces the entry.
      def restore(cancellation : Cancellation) : Bool
        root = CacheStore.root
        CacheStore.share(root) do
          stored = File.join(root, @name)
          next false unless Dir.exists?(stored)
          targets = @directories.map_with_index { |directory, index| {File.join(stored, index.to_s), locate(directory)} }
          targets.reject! { |_, target| File.info?(target, follow_symlinks: false) }
          # Tells `#prune` that the entry is in use.
          File.utime(Time.utc, Time.utc, stored)
          copy_all(targets, cancellation)
          true
        end
      end

      # Stores the directories of the project and returns whether the entry is new.
      def save(cancellation : Cancellation) : Bool
        root = CacheStore.root
        saved = CacheStore.share(root) { store(root, cancellation) }
        prune(root) if saved
        saved
      end

      private def copy_all(targets : Array({String, String}), cancellation : Cancellation) : Nil
        targets.each do |source, target|
          Dir.mkdir_p(File.dirname(target))
          copy(source, target)
          cancellation.check!
        end
      rescue ex : Interrupted
        raise ex
      rescue ex : Error | IO::Error
        targets.each { |_, target| TemporaryDirectory.remove(target, @stderr) }
        cancellation.check!
        @replace = true
        raise Damaged.new("could not restore the directories: #{ex.message}")
      end

      private def store(root : String, cancellation : Cancellation) : Bool
        stored = File.join(root, @name)
        return false if Dir.exists?(stored) && !@replace
        sources = @directories.map do |directory|
          source = locate(directory)
          next source if File.info?(source, follow_symlinks: false).try(&.type.directory?)
          raise Error.new("nothing stored, because #{directory} is not a directory after the run")
        end
        staging = staging_path(root)
        Dir.mkdir(staging, 0o700)
        begin
          sources.each_with_index do |source, index|
            copy(source, File.join(staging, index.to_s))
            cancellation.check!
          end
          publish(staging, stored, root)
        ensure
          TemporaryDirectory.remove(staging, @stderr) if Dir.exists?(staging)
        end
      end

      # Another run may have stored the same key in the meantime; its entry stays.
      private def publish(staging : String, stored : String, root : String) : Bool
        File.rename(stored, staging_path(root)) if @replace && Dir.exists?(stored)
        File.rename(staging, stored)
        true
      rescue ex : File::Error
        raise ex unless Dir.exists?(stored)
        false
      end

      # Deletes what interrupted runs left behind and entries that are no longer
      # needed, unless another run is using the cache.
      private def prune(root : String) : Nil
        File.open(File.join(root, LOCK), "a", 0o600) do |file|
          begin
            file.flock_exclusive(blocking: false)
          rescue IO::Error
            return
          end
          names = Dir.children(root)
          names.each { |name| TemporaryDirectory.remove(File.join(root, name), @stderr) if name.starts_with?(STAGING) }
          outdated(root, names).each do |name|
            # Renamed first, so that an interrupted removal leaves no incomplete entry.
            discarded = staging_path(root)
            File.rename(File.join(root, name), discarded)
            TemporaryDirectory.remove(discarded, @stderr)
          end
        end
      end

      private def outdated(root : String, names : Array(String)) : Array(String)
        now = Time.utc
        entries = names.compact_map do |name|
          next unless match = ENTRY.match(name)
          next unless info = File.info?(File.join(root, name), follow_symlinks: false)
          {name, match[1], info.modification_time}
        end
        entries.group_by { |_, group, _| group }.values.flat_map do |group|
          newest_first = group.sort_by { |_, _, used| used }.reverse!
          kept = newest_first.first(KEPT).select { |_, _, used| now - used <= UNUSED_LIMIT }
          (newest_first - kept).map { |name, _, _| name }
        end
      end

      # Keeps modification times: files that look newer than the sources of the
      # checkout would keep `make` from building them again.
      private def copy(source : String, target : String) : Nil
        result = Command.run("cp", ["-a", "--", source, target])
        return unless failure = Command.failure(result.status)
        raise Error.new("cp failed with #{failure}: #{result.output.strip}")
      end

      # Returns the path of *directory* in the project.
      #
      # Raises `Error` for a symbolic link in it, which could lead out of the checkout.
      private def locate(directory : String) : String
        directory.split('/').reduce(@project) do |parent, name|
          path = File.join(parent, name)
          if File.info?(path, follow_symlinks: false).try(&.type.symlink?)
            raise Error.new("#{directory} leads through a symbolic link")
          end
          path
        end
      end

      private def staging_path(root : String) : String
        File.join(root, "#{STAGING}#{Random::Secure.hex(8)}")
      end
    end
  end
end
