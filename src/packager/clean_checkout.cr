require "random/secure"
require "file_utils"
require "./error"
require "./git"

module Packager
  # A temporary checkout of one commit, without uncommitted or ignored files.
  class CleanCheckout
    # Returns the project directory inside the checkout.
    getter project : String
    # Returns the full id of the commit that is checked out.
    getter commit : String

    # Yields a checkout of *revision* from the repository of *project* and
    # removes it afterwards, with everything written to it.
    #
    # Raises `Error` when *project* is not in a git repository or does not
    # exist in *revision*.
    def self.open(project : String, revision : String = "HEAD", & : CleanCheckout -> T) : T forall T
      root = File.realpath(project)
      prefix = Git.prefix(root)
      commit = Git.commit?(root, revision) || raise Error.new("unknown revision #{revision.inspect}")
      base = File.realpath(Dir.tempdir)
      temporary = File.join(base, "packager-#{Process.pid}-#{Random::Secure.hex(8)}")
      Dir.mkdir(temporary, 0o700)
      begin
        tree = File.join(temporary, File.basename(root))
        # Hooks of the user's checkout must not run for a temporary one.
        Git.run(root, "-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet", "--detach", tree, commit)
        directory = prefix.empty? ? tree : File.join(tree, prefix)
        raise Error.new("#{prefix} does not exist in #{revision}") unless Dir.exists?(directory)
        yield new(directory, commit)
      ensure
        remove(root, temporary)
      end
    end

    protected def initialize(@project : String, @commit : String)
    end

    private def self.remove(root : String, temporary : String) : Nil
      FileUtils.rm_rf(temporary)
      Git.run(root, "worktree", "prune")
    rescue ex : Error | IO::Error
      STDERR.puts("packager: could not remove #{temporary}: #{ex.message}")
    end
  end
end
