require "../error"
require "./git"
require "../system/temporary_directory"

module Packager
  # A temporary checkout of one commit, without the uncommitted, untracked and
  # ignored files of the project it comes from.
  class CleanCheckout
    # Returns the directory of the project inside the checkout.
    getter project : String

    # Returns the top directory of the checkout, which differs from `#project`
    # when the project is a subdirectory of its repository.
    getter tree : String

    # Returns the full id of the commit that is checked out.
    getter commit : String

    # Yields a checkout of *revision* and removes it afterwards, with everything
    # that was written to it.
    #
    # *project* may be missing from the working tree. Raises `Error` when it is
    # not inside a git repository, and `NotFound` when it is not part of *revision*.
    def self.open(project : String, revision : String = "HEAD", & : CleanCheckout -> T) : T forall T
      top, prefix = Git.locate(project)
      commit = Git.commit?(top, revision) || raise Error.new("unknown revision #{revision.inspect}")
      temporary = TemporaryDirectory.create("packager")
      begin
        # The basename becomes the default package name in some build tools.
        tree = File.join(temporary, File.basename(top))
        # A post-checkout hook of the user must not change the clean tree.
        Git.run(top, "-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet", "--detach", tree, commit)
        directory = prefix.empty? ? tree : File.join(tree, prefix)
        raise NotFound.new("#{prefix} does not exist in #{revision}") unless Dir.exists?(directory)
        yield new(directory, tree, commit)
      ensure
        remove(top, temporary)
      end
    end

    protected def initialize(@project : String, @tree : String, @commit : String)
    end

    private def self.remove(top : String, temporary : String) : Nil
      TemporaryDirectory.remove(temporary)
      Git.run(top, "worktree", "prune")
    rescue ex : Error
      STDERR.puts("packager: could not remove the checkout from the repository: #{ex.message}")
    end
  end
end
