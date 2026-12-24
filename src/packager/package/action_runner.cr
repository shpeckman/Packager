require "../system/cancellation"
require "../workflow/job_output"
require "../workflow/masker"
require "../workflow/step_process"

module Packager
  # Executes manifest action commands without shell interpretation.
  class ActionRunner
    def initialize(
      @root : String,
      @manifest : Manifest,
      @output : String,
      @formats : Array(String),
      @platforms : Array(String),
      @stdout : IO,
      @stderr : IO,
      @cancellation : Cancellation = Cancellation.new,
    )
    end

    # Runs *commands* in order, for *platform* if given, and raises `Error` on
    # the first failure or `Interrupted` after a cancellation.
    def run(phase : String, commands : Array(Array(String)), artifacts : Array(Builder::Artifact) = [] of Builder::Artifact, platform : String? = nil) : Nil
      target = platform ? " for #{platform}" : ""
      environment = action_environment(phase, artifacts, platform)
      output = JobOutput.new(@stdout, @stderr, Masker.new([] of String))
      commands.each_with_index do |command, index|
        @stdout.puts("#{phase} action #{index + 1}/#{commands.size}#{target}: #{Command.display(command)}")
        @stdout.flush
        if failure = StepProcess.run(command, @root, environment, output, nil, @cancellation)
          raise Error.new("#{phase} action #{index + 1}#{target} #{failure}: #{Command.display(command)}")
        end
      rescue ex : IO::Error
        raise Error.new("could not run #{phase} action #{index + 1}#{target}: #{ex.message}")
      end
    ensure
      output.try(&.close)
    end

    private def action_environment(phase : String, artifacts : Array(Builder::Artifact), platform : String?) : Hash(String, String?)
      {
        "PACKAGER_PHASE"     => phase,
        "PACKAGER_PROJECT"   => @root,
        "PACKAGER_OUTPUT"    => @output,
        "PACKAGER_NAME"      => @manifest.name,
        "PACKAGER_VERSION"   => @manifest.version,
        "PACKAGER_FORMATS"   => @formats.join(','),
        "PACKAGER_PLATFORMS" => @platforms.join(','),
        # Set even without a platform, or a nested build would inherit the outer one.
        "PACKAGER_PLATFORM"  => platform || "",
        "PACKAGER_ARTIFACTS" => artifacts.map(&.path).join('\n'),
      } of String => String?
    end
  end
end
