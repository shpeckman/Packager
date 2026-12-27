require "digest/sha256"
require "random/secure"
require "../system/cancellation"
require "../package/checksum"
require "../system/command"
require "../error"
require "../git/git"
require "./matrix"
require "../system/temporary_directory"
require "./workflow"

module Packager
  # Keeps directories of clean runs for later clean runs of the same project.
  #
  # An entry never changes after it is stored. Everybody who reads or adds
  # entries holds a shared lock; deleting them takes the exclusive one.
  #
  # :nodoc:
  class CacheStore
    # Raised when an entry exists but is incomplete.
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

    # Yields while no other run uses the cache, or does nothing if one does.
    def self.reserve(root : String, & : ->) : Nil
      File.open(File.join(root, LOCK), "a", 0o600) do |file|
        begin
          file.flock_exclusive(blocking: false)
        rescue IO::Error
          return
        end
        yield
      end
    end

    # *project* is the directory of the project inside a clean checkout, and
    # *manifest* the path of its manifest from there. *tree* is the top directory
    # of that checkout. With *image*, entries are only shared between runs in
    # containers of the same image.
    def initialize(@project : String, @manifest : String, @stderr : IO, @tree : String? = nil, @image : String? = nil)
    end

    # Returns the entry for the current contents of the key files.
    #
    # Raises `Error` when the project does not fit the declaration in *cache*.
    def entry(workflow : String, leg : Matrix::Leg, cache : Workflow::Cache, inputs : Hash(String, String) = {} of String => String) : Entry
      cache.directories.each { |directory| reject_committed!(directory) }
      group = digest([FORMAT] + identity + [@manifest, workflow] + leg.to_a.sort.flat_map(&.to_a))[0, 16]
      parts = [group, machine] + container + [cache.directories.size.to_s] + cache.directories
      parts.concat(["inputs"] + inputs.to_a.sort.flat_map(&.to_a)) unless inputs.empty?
      cache.key.each { |path| parts << path << checksum(path) }
      Entry.new(@project, "#{group}-#{digest(parts)}", cache.directories, @stderr)
    end

    # Restoring over committed files would test something else than the commit.
    private def reject_committed!(directory : String) : Nil
      return if git("--literal-pathspecs", "ls-files", "-z", "--", directory).empty?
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
      common = git("rev-parse", "--git-common-dir").chomp
      prefix = git("rev-parse", "--show-prefix").chomp
      [File.realpath(File.expand_path(common, @project)), prefix]
    end

    # Without a container the key is the same as before there were any.
    private def container : Array(String)
      @image.try { |image| ["container", image] } || [] of String
    end

    # Names the repository, because a step may have created another one in the project.
    private def git(*arguments : String) : String
      if tree = @tree
        Git.run(@project, "--git-dir=#{File.join(tree, ".git")}", "--work-tree=#{tree}", *arguments)
      else
        Git.run(@project, *arguments)
      end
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
      def initialize(@project : String, @name : String, @directories : Array(String), @stderr : IO)
      end

      # Returns a directory that is in the place of a cached one already.
      def occupied : String?
        @directories.find { |directory| File.info?(locate(directory), follow_symlinks: false) }
      end

      # Copies the stored directories into the project and returns whether there were any.
      #
      # The project is as before when this raises. `Damaged` means that the
      # entry is incomplete; it is deleted then unless another run uses the cache.
      def restore(cancellation : Cancellation) : Bool
        root = CacheStore.root
        stored = File.join(root, @name)
        complete = CacheStore.share(root) do
          return false unless Dir.exists?(stored)
          next false unless complete?(stored)
          copy_all(stored, cancellation)
          # Tells `#prune` that the entry is still useful.
          File.utime(Time.utc, Time.utc, stored)
          true
        end
        return true if complete
        # Others may be reading the entry, so the shared lock is not enough.
        CacheStore.reserve(root) { discard(root, @name) if Dir.exists?(stored) && !complete?(stored) }
        raise Damaged.new("the stored directories are incomplete")
      end

      private def complete?(stored : String) : Bool
        @directories.each_index.all? { |index| Dir.exists?(File.join(stored, index.to_s)) }
      end

      # Stores the directories of the project and returns whether the entry is new.
      def save(cancellation : Cancellation) : Bool
        root = CacheStore.root
        saved = CacheStore.share(root) { store(root, cancellation) }
        prune if saved
        saved
      end

      private def copy_all(stored : String, cancellation : Cancellation) : Nil
        created = [] of String
        @directories.each_with_index do |directory, index|
          target = locate(directory)
          Dir.mkdir_p(File.dirname(target))
          Dir.mkdir(target)
          created << target
          copy(File.join(stored, index.to_s), target, cancellation)
        end
      rescue ex : Interrupted
        raise ex
      rescue ex : Error | IO::Error
        created.try(&.each { |target| TemporaryDirectory.remove(target, @stderr) })
        raise Error.new("could not restore the directories: #{ex.message}")
      end

      private def store(root : String, cancellation : Cancellation) : Bool
        stored = File.join(root, @name)
        return false if Dir.exists?(stored)
        sources = @directories.map do |directory|
          source = locate(directory)
          next source if File.info?(source, follow_symlinks: false).try(&.type.directory?)
          raise Error.new("nothing stored, because #{directory} is not a directory after the run")
        end
        staging = staging_path(root)
        Dir.mkdir(staging, 0o700)
        begin
          sources.each_with_index do |source, index|
            target = File.join(staging, index.to_s)
            Dir.mkdir(target)
            copy(source, target, cancellation)
          end
          publish(staging, stored)
        ensure
          TemporaryDirectory.remove(staging, @stderr) if Dir.exists?(staging)
        end
      end

      # Another run may have stored the same key in the meantime; its entry stays.
      private def publish(staging : String, stored : String) : Bool
        File.rename(staging, stored)
        true
      rescue ex : File::Error
        raise ex unless Dir.exists?(stored)
        false
      end

      # Deletes what interrupted runs left behind and entries that are no longer
      # needed, unless another run is using the cache.
      def prune : Nil
        root = CacheStore.root
        CacheStore.reserve(root) do
          names = Dir.children(root)
          names.each { |name| TemporaryDirectory.remove(File.join(root, name), @stderr) if name.starts_with?(STAGING) }
          outdated(root, names).each { |name| discard(root, name) }
        end
      end

      # Renames the entry first, so that an interrupted removal leaves no incomplete one.
      private def discard(root : String, name : String) : Nil
        discarded = staging_path(root)
        File.rename(File.join(root, name), discarded)
        TemporaryDirectory.remove(discarded, @stderr)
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

      # Copies the contents and attributes of one directory to another.
      #
      # Keeps modification times: files that look newer than the sources of the
      # checkout would keep `make` from building them again.
      private def copy(source : String, target : String, cancellation : Cancellation) : Nil
        result = Command.run("cp", ["-aT", "--", source, target], cancellation: cancellation)
        # Ctrl-C also ends `cp`; the pause lets Packager notice the signal itself.
        sleep(1.millisecond)
        cancellation.check!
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
