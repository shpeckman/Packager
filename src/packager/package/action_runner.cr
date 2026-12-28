require "../system/cancellation"
require "../workflow/job_output"
require "../workflow/masker"
require "../workflow/step_process"

module Packager
  # Executes manifest action commands without shell interpretation.
  #
  # The actions get *secrets* in their environment, and their output is masked.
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
      @secrets : Hash(String, String) = {} of String => String,
    )
    end

    # Runs *commands* in order, for *platform* if given, and raises `Error` on
    # the first failure or `Interrupted` after a cancellation.
    def run(phase : String, commands : Array(Array(String)), artifacts : Array(Builder::Artifact) = [] of Builder::Artifact, platform : String? = nil) : Nil
      target = platform ? " for #{platform}" : ""
      environment = action_environment(phase, artifacts, platform)
      masker = Masker.new(@secrets.values)
      output = JobOutput.new(@stdout, @stderr, masker)
      commands.each_with_index do |command, index|
        # Arguments are masked before quoting, which could change a secret.
        shown = Command.display(command.map { |argument| masker.mask(argument) })
        @stdout.puts("#{phase} action #{index + 1}/#{commands.size}#{target}: #{shown}")
        @stdout.flush
        if failure = StepProcess.run(command, @root, environment, output, nil, @cancellation)
          raise Error.new("#{phase} action #{index + 1}#{target} #{failure}: #{shown}")
        end
      rescue ex : IO::Error
        # The message of the exception could quote a secret.
        raise Error.new("could not run #{phase} action #{index + 1}#{target}: #{masker.empty? ? ex.message : ex.os_error.try(&.message) || "unknown error"}")
      end
    ensure
      output.try(&.close)
    end

    private def action_environment(phase : String, artifacts : Array(Builder::Artifact), platform : String?) : Hash(String, String?)
      environment = {} of String => String?
      environment.merge!(@secrets)
      environment.merge!({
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
      })
    end
  end
end
