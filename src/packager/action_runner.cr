module Packager
  # Executes manifest action commands without shell interpretation.
  class ActionRunner
    def initialize(
      @root : String,
      @manifest : Manifest,
      @output : String,
      @formats : Array(String),
      @stdout : IO,
      @stderr : IO,
    )
    end

    # Runs *commands* in order and raises `Error` on the first failure.
    def run(phase : String, commands : Array(Array(String)), artifacts : Array(Builder::Artifact) = [] of Builder::Artifact) : Nil
      commands.each_with_index do |command, index|
        @stdout.puts("#{phase} action #{index + 1}/#{commands.size}: #{Command.display(command)}")
        @stdout.flush
        if failure = Command.stream(command, @root, action_environment(phase, artifacts), @stdout, @stderr)
          raise Error.new("#{phase} action #{index + 1} failed with #{failure}: #{Command.display(command)}")
        end
      rescue ex : IO::Error
        raise Error.new("could not run #{phase} action #{index + 1}: #{ex.message}")
      end
    end

    private def action_environment(phase : String, artifacts : Array(Builder::Artifact)) : Hash(String, String)
      {
        "PACKAGER_PHASE"     => phase,
        "PACKAGER_PROJECT"   => @root,
        "PACKAGER_OUTPUT"    => @output,
        "PACKAGER_NAME"      => @manifest.name,
        "PACKAGER_VERSION"   => @manifest.version,
        "PACKAGER_FORMATS"   => @formats.join(','),
        "PACKAGER_ARTIFACTS" => artifacts.map(&.path).join('\n'),
      }
    end
  end
end
