require "./error"
require "./git"

module Packager
  # The git hook that runs a workflow before every push.
  module PushHook
    MARKER = "# Installed by `packager hook install`; running it again replaces this file."

    # Installs the hook for the repository of *project* and returns its path.
    #
    # The hook runs *packager* with *arguments*, followed by *workflow*, the
    # project path and the remote. Raises `Error` instead of replacing a hook
    # that Packager did not install or writing to hooks shared by all repositories.
    def self.install(project : String, workflow : String, packager : String, arguments : Array(String)) : String
      root = File.realpath(project)
      directory = Git.locate(root)[1].presence || "."
      reject_shared_hooks!(root)
      path = File.join(Git.path(root, "hooks"), "pre-push")
      if File.info?(path, follow_symlinks: false) && !installed?(path)
        raise Error.new("#{path} already exists; add the workflow to it or remove it first")
      end
      command = [packager, "hook", "pre-push"] + arguments + ["--", workflow, directory]
      Dir.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n#{MARKER}\nexec #{Process.quote_posix(command)} \"$@\"\n")
      File.chmod(path, 0o755)
      path
    end

    # Removes the hook from the repository of *project* and returns its path.
    #
    # Raises `Error` when there is no hook or Packager did not install it.
    def self.uninstall(project : String) : String
      root = File.realpath(project)
      reject_shared_hooks!(root)
      path = File.join(Git.path(root, "hooks"), "pre-push")
      raise Error.new("#{path} does not exist; there is no hook to uninstall") unless File.info?(path, follow_symlinks: false)
      raise Error.new("#{path} was not installed by Packager; remove it yourself") unless installed?(path)
      File.delete(path)
      path
    end

    # Returns the commits that a push sends, read from the *input* of a pre-push hook.
    #
    # Deleted refs and tags that do not point to a commit are left out.
    def self.commits(root : String, input : IO) : Array(String)
      commits = [] of String
      input.each_line do |line|
        next if line.blank?
        # LOCAL_REF LOCAL_ID REMOTE_REF REMOTE_ID, where LOCAL_REF may be an expression with spaces.
        id = line.split(' ')[-3]? || raise Error.new("unexpected pre-push input: #{line.inspect}")
        next if id.each_char.all?('0')
        # A tag may name a tree or a file, which no workflow can check out.
        next unless Git.object_type(root, id) == "commit"
        commits << (Git.commit?(root, id) || raise Error.new("could not read the pushed commit #{id}"))
      end
      commits.uniq!
    end

    private def self.installed?(path : String) : Bool
      info = File.info?(path, follow_symlinks: false)
      !info.nil? && info.file? && File.read(path).includes?(MARKER)
    end

    private def self.reject_shared_hooks!(root : String) : Nil
      setting = Git.run?(root, "config", "--show-scope", "--get", "core.hooksPath")
      scope = setting.try(&.split('\t').first)
      return unless scope == "global" || scope == "system"
      raise Error.new("core.hooksPath in the #{scope} git configuration shares hooks between repositories; set it for this repository first")
    end
  end
end
