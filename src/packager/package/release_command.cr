require "../error"
require "../git/git"
require "../system/cancellation"
require "./masked_command"

module Packager
  # Starts the user's own command that releases a project.
  class ReleaseCommand
    LEVELS = ["patch", "minor", "major"]

    # Releases the project in *root* with *command*, which gets the *level*,
    # `--release` and `--local` as arguments when they are given.
    #
    # Raises `Error` inside a workflow and outside the top directory of a repository.
    def initialize(@command : Array(String), @root : String, @level : String? = nil, @release : Bool = false, @local : Bool = false)
      if workflow = ENV["PACKAGER_WORKFLOW"]?.presence
        # A release pushes a commit, which would start a runner again.
        raise Error.new("the workflow #{workflow} must not start a release; use packager ci to build packages in a workflow")
      end
      if (level = @level) && !LEVELS.includes?(level)
        raise Error.new("unknown level #{level.inspect}; choose #{LEVELS.join(", ")}")
      end
      raise Error.new("--local only builds packages; it takes no level and no --release") if @local && (@level || @release)
      # The command could take the repositories below another directory for its targets.
      _, prefix = Git.locate(@root)
      raise Error.new("#{@root} is not the top directory of its repository") unless prefix.empty?
    end

    # Returns the command with its arguments.
    def arguments : Array(String)
      arguments = @command.dup
      @level.try { |level| arguments << level }
      arguments << "--release" if @release
      arguments << "--local" if @local
      arguments
    end

    # Runs the command with *secrets* in its environment and masked in its output.
    #
    # Raises `Error` when it fails and `Interrupted` when cancelled.
    def run(secrets : Hash(String, String), stdout : IO, stderr : IO, cancellation : Cancellation) : Nil
      MaskedCommand.run(arguments, @root, secrets, "the package command", stdout, stderr, cancellation)
    end
  end
end
