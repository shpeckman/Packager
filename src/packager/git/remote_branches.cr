require "uri"
require "../system/cancellation"
require "../system/command"
require "../error"
require "./git"
require "./repository"

module Packager
  # Follows branches of a git remote without touching the user's own branches,
  # remote-tracking branches or working tree.
  #
  # Fetched commits are kept by refs below `refs/packager/`.
  class RemoteBranches
    # The time that one listing or one fetch may take.
    LIST_LIMIT  = 1.minute
    FETCH_LIMIT = 15.minutes

    # Returns the name of the remote.
    getter remote : String

    # Returns the name of the remote to follow in the repository at *top*:
    # *name*, else the only remote, else `origin`.
    #
    # Raises `Error` when the repository has no such remote.
    def self.remote(top : String, name : String? = nil) : String
      remotes = Git.run(top, "remote").lines
      name ||= remotes.size == 1 ? remotes.first : "origin"
      raise Error.new("the repository #{top} has no remote #{name}") unless remotes.includes?(name)
      name
    end

    # Deletes the refs that keep the commits fetched for *owner*.
    def self.forget(top : String, owner : String) : Nil
      Git.run(top, "for-each-ref", "--format=%(refname)", "refs/packager/#{owner}/").each_line do |ref|
        Git.run(top, "update-ref", "-d", ref)
      end
    end

    # Follows *remote* of the repository at *top*; *owner* separates the
    # fetched commits from those of other users of this class.
    def initialize(@top : String, @remote : String, @owner : String, @cancellation : Cancellation = Cancellation.new)
    end

    # Returns the name of the remote's default branch.
    def default : String
      list("--symref", @remote, "HEAD").each_line do |line|
        target, _, name = line.partition('\t')
        return target.lchop("ref: refs/heads/") if name == "HEAD" && target.starts_with?("ref: refs/heads/")
      end
      raise Error.new("the remote #{@remote} has no default branch; use --branch")
    end

    # Returns the current commit id of each of *branches* that exists on the remote.
    def tips(branches : Array(String)) : Hash(String, String)
      refs = branches.map { |branch| "refs/heads/#{branch}" }
      tips = {} of String => String
      list(@remote, refs).each_line do |line|
        commit, _, ref = line.partition('\t')
        # Git also lists refs that only end with the pattern.
        tips[ref.lchop("refs/heads/")] = commit if refs.includes?(ref)
      end
      tips
    end

    # Fetches *branch* and returns the id of its commit.
    def fetch(branch : String) : String
      # Encoded names have no slash, so `a` cannot get in the way of a later `a/b`.
      ref = "refs/packager/#{@owner}/#{URI.encode_path_segment(branch)}"
      git([
        "-c", "core.hooksPath=/dev/null", "fetch", "--quiet", "--no-tags", "--no-prune",
        "--no-write-fetch-head", "--no-recurse-submodules",
        # Without this, git also updates the remote-tracking branch.
        "--refmap=",
        @remote, "+refs/heads/#{branch}:#{ref}",
      ], FETCH_LIMIT)
      Git.commit?(@top, ref) || raise Error.new("#{branch} of #{@remote} is not a commit")
    end

    # Returns the repository on GitHub or GitLab that the remote pushes to, or
    # `nil` when it is on another host.
    def repository : Repository?
      Repository.resolve(Git.run(@top, "remote", "get-url", "--push", @remote).lines.first)
    end

    private def list(*arguments) : String
      git(["ls-remote"] + arguments.to_a.flatten, LIST_LIMIT)
    end

    private def git(arguments : Array(String), limit : Time::Span) : String
      output = IO::Memory.new
      result = Command.run("git", arguments, chdir: @top, env: environment, stdout: output, limit: limit, cancellation: @cancellation)
      raise Error.new("git: #{result.output.strip.presence || "failed"}") unless result.status.success?
      output.to_s
    end

    # Nobody can answer a password prompt.
    private def environment : Hash(String, String?)
      Git.environment.merge!({
        "GIT_TERMINAL_PROMPT" => "0",
        "GIT_ASKPASS"         => "",
        "SSH_ASKPASS_REQUIRE" => "never",
      } of String => String?)
    end
  end
end
