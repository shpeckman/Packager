require "random/secure"
require "file_utils"
require "./command"
require "./error"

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
      prefix = git(root, "rev-parse", "--show-prefix").chomp
      commit = resolve(root, revision)
      base = File.realpath(Dir.tempdir)
      temporary = File.join(base, "packager-#{Process.pid}-#{Random::Secure.hex(8)}")
      Dir.mkdir(temporary, 0o700)
      begin
        tree = File.join(temporary, File.basename(root))
        # Hooks of the user's checkout must not run for a temporary one.
        git(root, "-c", "core.hooksPath=/dev/null", "worktree", "add", "--quiet", "--detach", tree, commit)
        directory = prefix.empty? ? tree : File.join(tree, prefix.rchop('/'))
        raise Error.new("#{prefix.rchop('/')} does not exist in #{revision}") unless Dir.exists?(directory)
        yield new(directory, commit)
      ensure
        remove(root, temporary)
      end
    end

    # Returns an environment that removes the variables which tie git to
    # another repository, such as `GIT_DIR` inside git hooks.
    def self.environment : Hash(String, String?)
      names = Command.run!("git", ["rev-parse", "--local-env-vars"]).lines
      names.to_h { |name| {name, nil.as(String?)} }
    end

    protected def initialize(@project : String, @commit : String)
    end

    private def self.resolve(root : String, revision : String) : String
      git(root, "rev-parse", "--verify", "--quiet", "--end-of-options", "#{revision}^{commit}").strip
    rescue Error
      raise Error.new("unknown revision #{revision.inspect}")
    end

    private def self.git(root : String, *arguments : String) : String
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run("git", arguments.to_a, env: environment, chdir: root, output: output, error: error)
      raise Error.new("git: #{error.to_s.strip.presence || "failed"}") unless status.success?
      output.to_s
    rescue ex : IO::Error
      raise Error.new("could not run git: #{ex.message}")
    end

    private def self.remove(root : String, temporary : String) : Nil
      FileUtils.rm_rf(temporary)
      git(root, "worktree", "prune")
    rescue ex : Error | IO::Error
      STDERR.puts("packager: could not remove #{temporary}: #{ex.message}")
    end
  end
end
