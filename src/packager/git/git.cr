require "../system/command"
require "../error"

module Packager
  # Runs git for a project, independent of the git command that started Packager.
  module Git
    # Returns an environment that removes the variables which tie git to
    # another repository, such as `GIT_DIR` inside git hooks.
    def self.environment : Hash(String, String?)
      names = Command.run!("git", ["rev-parse", "--local-env-vars"]).lines
      names.to_h { |name| {name, nil.as(String?)} }
    end

    # Returns `environment` for calls where nobody can answer a password prompt.
    def self.unattended_environment : Hash(String, String?)
      environment.merge!({"GIT_TERMINAL_PROMPT" => "0", "GIT_ASKPASS" => "", "SSH_ASKPASS_REQUIRE" => "never"} of String => String?)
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

    # Returns the type of the object *id*, looking through annotated tags.
    #
    # Raises `Error` when the repository does not have the object.
    def self.object_type(root : String, id : String) : String
      run(root, "cat-file", "-t", "#{id}^{}").chomp
    end

    # Returns the top of the repository that contains *path*, and the path below
    # it, which is empty at the top. The last directories of *path* may be missing.
    def self.locate(path : String) : {String, String}
      existing = File.expand_path(path)
      missing = [] of String
      until Dir.exists?(existing)
        missing.unshift(File.basename(existing))
        existing = File.dirname(existing)
      end
      top = run(existing, "rev-parse", "--show-toplevel").chomp
      prefix = run(existing, "rev-parse", "--show-prefix").chomp.rchop('/')
      {top, ([prefix] + missing).reject(&.empty?).join('/')}
    end

    # Returns the absolute path that git uses for *name* inside its directory.
    def self.path(root : String, name : String) : String
      File.expand_path(run(root, "rev-parse", "--git-path", name).chomp, root)
    end

    # Returns the URL that a plain `git push` in *root* sends to.
    def self.push_url(root : String) : String
      # The short form would be ambiguous when a tag has the name of the branch.
      branch = run?(root, "symbolic-ref", "--quiet", "HEAD").try(&.lchop("refs/heads/"))
      remotes = run(root, "remote").lines
      remote = branch.try { |name| run?(root, "config", "--get", "branch.#{name}.pushRemote") }
      remote ||= run?(root, "config", "--get", "remote.pushDefault")
      remote ||= branch.try { |name| run?(root, "config", "--get", "branch.#{name}.remote") }
      remote ||= remotes.size == 1 ? remotes.first : "origin"
      # The settings may also hold a URL instead of the name of a remote.
      if remote == "origin" || remotes.includes?(remote)
        run(root, "remote", "get-url", "--push", remote).chomp
      else
        rewrite_push(root, remote) || run(root, "ls-remote", "--get-url", remote).chomp
      end
    end

    # Returns *url* rewritten by the `pushInsteadOf` settings, or `nil` when none matches.
    #
    # Like git, takes the longest matching prefix. Among equally long ones the
    # base that has the first `pushInsteadOf` setting of all wins, even if that
    # setting does not match.
    private def self.rewrite_push(root : String, url : String) : String?
      # Not --get-regexp, which skips names that are invalid in the current locale.
      settings = run?(root, "config", "-z", "--list") || return
      prefixes = {} of String => Array(String)
      settings.split('\0') do |setting|
        key, separator, prefix = setting.partition('\n')
        next if separator.empty? || !key.starts_with?("url.") || !key.ends_with?(".pushinsteadof")
        (prefixes[key.lchop("url.").rchop(".pushinsteadof")] ||= [] of String) << prefix
      end
      rules = prefixes.flat_map do |base, values|
        values.select { |prefix| url.starts_with?(prefix) }.map { |prefix| {base, prefix} }
      end
      base, prefix = rules.max_by?(&.last.bytesize) || return
      base + url.lchop(prefix)
    end
  end
end
