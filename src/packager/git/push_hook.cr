require "../error"
require "./git"

module Packager
  # The git hook that runs workflows for every push.
  module PushHook
    MARKER = "# Installed by `packager hook install`; running it again replaces this file."

    # The whole hook: one command of plain and quoted words, as `Process.quote_posix` writes them.
    private WORD    = %q((?:[^\s'"\\\\$`;&|<>()#*?\[\]{}~!]|'[^']*'|"'")+)
    private PATTERN = /\A#!\/bin\/sh\n#{Regex.escape(MARKER)}\nexec #{WORD} hook pre-push(?: #{WORD})* --(?: #{WORD})? #{WORD} "\$@"\n\z/

    # Installs the hook for the repository of *project* and returns its path.
    #
    # Without a *workflow*, the hook follows the `pushes` rules of the manifest.
    # The hook runs *packager* with *arguments*, followed by *workflow*, the
    # project path and the remote. Raises `Error` instead of replacing a hook
    # that Packager did not install, or that was changed since, or writing to hooks shared by all repositories.
    def self.install(project : String, workflow : String?, packager : String, arguments : Array(String)) : String
      root = File.realpath(project)
      directory = Git.locate(root)[1].presence || "."
      reject_shared_hooks!(root)
      path = File.join(Git.path(root, "hooks"), "pre-push")
      if File.info?(path, follow_symlinks: false)
        case origin(path)
        in .foreign? then raise Error.new("#{path} already exists; add the workflow to it or remove it first")
        in .changed? then raise Error.new("#{path} was changed after its installation; edit it or remove it first")
        in .packager?
        end
      end
      command = [packager, "hook", "pre-push"] + arguments + ["--", workflow, directory].compact
      Dir.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n#{MARKER}\nexec #{Process.quote_posix(command)} \"$@\"\n")
      File.chmod(path, 0o755)
      path
    end

    # Removes the hook from the repository of *project* and returns its path.
    #
    # Raises `Error` when there is no hook, Packager did not install it or it was changed since.
    def self.uninstall(project : String) : String
      root = File.realpath(project)
      reject_shared_hooks!(root)
      path = File.join(Git.path(root, "hooks"), "pre-push")
      raise Error.new("#{path} does not exist; there is no hook to uninstall") unless File.info?(path, follow_symlinks: false)
      case origin(path)
      in .foreign?  then raise Error.new("#{path} was not installed by Packager; remove it yourself")
      in .changed?  then raise Error.new("#{path} was changed after its installation; remove it yourself")
      in .packager? then File.delete(path)
      end
      path
    end

    # Who wrote a `pre-push` hook.
    enum Origin
      # Written by `PushHook.install`.
      Packager
      # Written by `PushHook.install` and edited afterwards.
      Changed
      # Not written by Packager.
      Foreign
    end

    # The `pre-push` hook of a repository.
    #
    # *workflow* and *project* are only known for a hook of `Origin::Packager`;
    # there, a missing *workflow* means that the hook follows the push rules of the manifest.
    record Installed, path : String, origin : Origin, workflow : String?, project : String?

    # Returns the `pre-push` hook of the repository that contains *project*, or `nil` when it has none.
    def self.installed(project : String) : Installed?
      root = File.realpath(project)
      top = Git.locate(root)[0]
      path = File.join(Git.path(root, "hooks"), "pre-push")
      return unless File.info?(path, follow_symlinks: false)
      origin = origin(path)
      return Installed.new(path, origin, nil, nil) unless origin.packager?

      # The command ends with: -- [WORKFLOW] DIRECTORY "$@". A quoted word may contain newlines.
      words = Process.parse_arguments_posix(File.read(path).partition("\n#{MARKER}\n")[2])
      workflow = words[-3] unless words[-3] == "--"
      Installed.new(path, origin, workflow, Path[top].join(words[-2]).normalize.to_s)
    end

    # A pushed ref of the remote and the commit it is to point to.
    record Update, ref : String, id : String, commit : String

    # Returns the updates in the *input* git gives a pre-push hook.
    #
    # Deleted refs and tags that do not point to a commit are left out.
    def self.updates(root : String, input : IO) : Array(Update)
      updates = [] of Update
      input.each_line do |line|
        next if line.blank?
        # LOCAL_REF LOCAL_ID REMOTE_REF REMOTE_ID, where LOCAL_REF may be an expression with spaces.
        words = line.split(' ')
        raise Error.new("unexpected pre-push input: #{line.inspect}") if words.size < 4
        id, ref = words[-3], words[-2]
        next if id.each_char.all?('0')
        # A tag may name a tree or a file, which no workflow can check out.
        next unless Git.object_type(root, id) == "commit"
        commit = Git.commit?(root, id) || raise Error.new("could not read the pushed commit #{id}")
        updates << Update.new(ref, id, commit)
      end
      updates
    end

    private def self.origin(path : String) : Origin
      info = File.info?(path, follow_symlinks: false)
      return Origin::Foreign unless info && info.file?
      content = File.read(path)
      return Origin::Foreign unless content.includes?(MARKER)
      content.valid_encoding? && content.matches?(PATTERN) ? Origin::Packager : Origin::Changed
    end

    private def self.reject_shared_hooks!(root : String) : Nil
      setting = Git.run?(root, "config", "--show-scope", "--get", "core.hooksPath")
      scope = setting.try(&.split('\t').first)
      return unless scope == "global" || scope == "system"
      raise Error.new("core.hooksPath in the #{scope} git configuration shares hooks between repositories; set it for this repository first")
    end
  end
end
