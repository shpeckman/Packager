module Packager
  # Installs and runs the pre-commit hook, which runs the commands of the user configuration.
  module PreCommitHook
    private KILL_PATIENCE = 5.seconds
    private PATTERN       = /\A#!\/bin\/sh\n#{Regex.escape(HookFile::MARKER)}\nexec #{HookFile::WORD} hook pre-commit "\$@"\n\z/

    # Installs the hook in the repository of *project* and returns its path.
    #
    # Raises `Error` if another pre-commit hook exists.
    def self.install(project : String, packager : String) : String
      root = File.realpath(project)
      command = Process.quote_posix([packager, "hook", "pre-commit"])
      file(root).install(command, "add this line near its top, before any exec or exit: #{command} || exit $?")
    end

    # Removes the installed hook from the repository of *project* and returns its path.
    def self.uninstall(project : String) : String
      file(File.realpath(project)).uninstall
    end

    # Returns the path and origin of the repository's pre-commit hook, or `nil` if it has none.
    def self.installed(project : String) : {String, HookFile::Origin}?
      hook = file(File.realpath(project))
      {hook.path, hook.origin} if hook.exists?
    end

    # Runs *commands* in order in *root* and returns the exit status of the first that fails, or 0.
    def self.run(root : String, commands : Array(Array(String)), cancellation : Cancellation, error : IO) : Int32
      commands.each do |command|
        cancellation.check!
        status = execute(root, command, cancellation)
        next if status.success?
        error.puts("packager: pre-commit command failed: #{Command.display(command)}")
        return status.exit_code? || 1
      end
      0
    end

    private def self.file(root : String) : HookFile
      HookFile.new(root, "pre-commit", PATTERN)
    end

    # Keeps git's environment: `git commit -a` names a temporary index in it.
    private def self.execute(root : String, command : Array(String), cancellation : Cancellation) : Process::Status
      process = begin
        Process.new(command.first, command[1..], chdir: root,
          input: Process::Redirect::Inherit, output: Process::Redirect::Inherit, error: Process::Redirect::Inherit)
      rescue ex : IO::Error
        raise Error.new("could not run #{Command.display(command)}: #{ex.message}")
      end
      finished = Channel(Process::Status).new(1)
      spawn { finished.send(process.wait) }
      select
      when status = finished.receive
        status
      when cancellation.channel.receive?
        ProcessTree.new(process.pid, grouped: false).stop(Signal::TERM, KILL_PATIENCE)
        finished.receive
        raise Interrupted.new(cancellation.signal || Signal::TERM)
      end
    end
  end
end
