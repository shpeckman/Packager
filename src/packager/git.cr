require "./command"
require "./error"

module Packager
  # Runs git for a project, independent of the git command that started Packager.
  module Git
    # Returns an environment that removes the variables which tie git to
    # another repository, such as `GIT_DIR` inside git hooks.
    def self.environment : Hash(String, String?)
      names = Command.run!("git", ["rev-parse", "--local-env-vars"]).lines
      names.to_h { |name| {name, nil.as(String?)} }
    end

    # Returns the standard output of git run in *root*.
    #
    # Raises `Error` with the message of git when it fails.
    def self.run(root : String, *arguments : String) : String
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run("git", arguments.to_a, env: environment, chdir: root, output: output, error: error)
      raise Error.new("git: #{error.to_s.strip.presence || "failed"}") unless status.success?
      output.to_s
    rescue ex : IO::Error
      raise Error.new("could not run git: #{ex.message}")
    end

    # Returns the output of git without the final newline, or `nil` when it fails or prints nothing.
    def self.run?(root : String, *arguments : String) : String?
      run(root, *arguments).chomp.presence
    rescue Error
      nil
    end

    # Returns the id of the commit that *revision* names, or `nil` when there is none.
    def self.commit?(root : String, revision : String) : String?
      run?(root, "rev-parse", "--verify", "--quiet", "--end-of-options", "#{revision}^{commit}")
    end

    # Returns the path of *root* below the top of its repository; empty at the top.
    def self.prefix(root : String) : String
      run(root, "rev-parse", "--show-prefix").chomp.rchop('/')
    end

    # Returns the absolute path that git uses for *name* inside its directory.
    def self.path(root : String, name : String) : String
      File.expand_path(run(root, "rev-parse", "--git-path", name).chomp, root)
    end

    # Returns the URL that a plain `git push` in *root* sends to.
    def self.push_url(root : String) : String
      branch = run?(root, "symbolic-ref", "--quiet", "--short", "HEAD")
      remote = branch.try { |name| run?(root, "config", "--get", "branch.#{name}.pushRemote") }
      remote ||= run?(root, "config", "--get", "remote.pushDefault")
      remote ||= branch.try { |name| run?(root, "config", "--get", "branch.#{name}.remote") }
      run(root, "remote", "get-url", "--push", remote || "origin").chomp
    end
  end
end
