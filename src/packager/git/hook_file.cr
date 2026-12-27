require "../error"
require "./git"

module Packager
  # Installs and removes one Git hook of a repository without touching hooks of others.
  struct HookFile
    MARKER = "# Installed by `packager hook install`; running it again replaces this file."

    # :nodoc:
    # Matches one argument as `Process.quote_posix` writes it.
    WORD = %q((?:[^\s'"\\\\$`;&|<>()#*?\[\]{}~!]|'[^']*'|"'")+)

    # Says who wrote a hook.
    enum Origin
      # Installed by Packager and unchanged.
      Packager
      # Installed by Packager and edited since.
      Changed
      # Written by something else.
      Foreign
    end

    getter path : String

    # Creates the hook *name* of the repository at *root*; *pattern* matches the
    # whole file as Packager writes it.
    def initialize(@root : String, name : String, @pattern : Regex)
      @path = File.join(Git.path(@root, "hooks"), name)
    end

    def exists? : Bool
      !File.info?(@path, follow_symlinks: false).nil?
    end

    # Returns who wrote the hook.
    def origin : Origin
      info = File.info?(@path, follow_symlinks: false)
      return Origin::Foreign unless info && info.file?
      content = File.read(@path)
      return Origin::Foreign unless content.includes?(MARKER)
      content.valid_encoding? && content.matches?(@pattern) ? Origin::Packager : Origin::Changed
    end

    # Writes a hook that runs the shell-quoted *command* and returns its path.
    #
    # Raises `Error` when another hook is in the way; *advice* tells the user what
    # to do about it.
    def install(command : String, advice : String) : String
      reject_shared_hooks!
      if exists?
        case origin
        in .packager?
        in .changed?
          raise Error.new("#{@path} was changed after its installation; edit it or remove it first")
        in .foreign?
          raise Error.new("#{@path} already exists; #{advice}")
        end
      end
      Dir.mkdir_p(File.dirname(@path))
      File.write(@path, "#!/bin/sh\n#{MARKER}\nexec #{command} \"$@\"\n")
      File.chmod(@path, 0o755)
      @path
    end

    # Removes the hook and returns its path.
    #
    # Raises `Error` when Packager did not install it or it was changed since.
    def uninstall : String
      reject_shared_hooks!
      raise Error.new("#{@path} does not exist; there is no hook to uninstall") unless exists?
      case origin
      in .packager?
      in .changed?
        raise Error.new("#{@path} was changed after its installation; remove it yourself")
      in .foreign?
        raise Error.new("#{@path} was not installed by Packager; remove it yourself")
      end
      File.delete(@path)
      @path
    end

    private def reject_shared_hooks! : Nil
      setting = Git.run?(@root, "config", "--show-scope", "--get", "core.hooksPath")
      scope = setting.try(&.split('\t').first)
      return unless scope.in?("global", "system")
      raise Error.new("core.hooksPath in the #{scope} git configuration shares hooks between repositories; set it for this repository first")
    end
  end
end
