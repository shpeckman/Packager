require "./cancellation"
require "./command"
require "./error"
require "./export_file"
require "./github"
require "./manifest"
require "./masker"
require "./step_process"
require "./workflow_plan"

module Packager
  # Runs the steps of one planned job.
  #
  # :nodoc:
  class JobRunner
    # What all jobs of a run share.
    record Context,
      root : String,
      manifest : Manifest,
      packager : String,
      environment : Hash(String, String?),
      cancellation : Cancellation,
      masker : Masker = Masker.new([] of String)

    def initialize(
      @context : Context,
      @job : WorkflowPlan::Job,
      @stdout : IO,
      @stderr : IO,
      @github : GitHub?,
    )
      @exported = {} of String => String
    end

    # Runs the steps and returns the first failure that fails the job.
    #
    # Later failures and tolerated ones are only reported.
    def run : String?
      ExportFile.open { |exports| run_steps(exports) }
    end

    private def run_steps(exports : ExportFile) : String?
      failure = nil
      @job.steps.each_with_index do |step, index|
        next unless step.condition.met?(!failure.nil?)
        @context.cancellation.check!
        position = @job.position(index)
        title = mask("#{position}: #{display(step)}")
        next unless message = announce(title) { run_step(step, position, exports) }
        message = mask(message)
        if step.continue_on_error?
          warn("#{message} (continuing)")
        elsif failure
          report(message)
        else
          failure = message
        end
      end
      failure
    end

    private def announce(title : String, & : -> String?) : String?
      if github = @github
        failure = nil
        github.group(title) { failure = yield }
        failure
      else
        @stdout.puts(title)
        @stdout.flush
        yield
      end
    end

    private def warn(message : String) : Nil
      @stderr.puts("packager: #{message}")
      @github.try(&.warning(message))
    end

    private def report(message : String) : Nil
      @stderr.puts("packager: #{message}")
      @github.try(&.error(message))
    end

    private def mask(text : String) : String
      @context.masker.mask(text)
    end

    # Arguments are masked before quoting, which could change a secret.
    private def display(step : Workflow::Step) : String
      Command.display(step.run.map { |argument| mask(argument) })
    end

    private def run_step(step : Workflow::Step, position : String, exports : ExportFile) : String?
      directory = step.directory.try { |path| File.join(@context.root, path) } || @context.root
      # Checked per step because an earlier step may create the directory.
      return "#{position} directory not found: #{directory}" unless Dir.exists?(directory)
      command = step.run
      command = [@context.packager] + command[1..] if command.first == "packager"
      failure = with_output do |stdout, stderr|
        StepProcess.run(
          command, directory, environment(step, exports), stdout, stderr,
          step.timeout.try(&.seconds), @context.cancellation
        )
      end
      failure = "#{position} #{failure}: #{display(step)}" if failure
      # A failed step exports too, so that later cleanup steps see its variables.
      begin
        @exported.merge!(exports.take(@job.workflow.secrets))
      rescue ex : Error
        failure = failure ? "#{failure}; #{ex.message}" : "#{position} #{ex.message}"
      end
      failure
    rescue ex : IO::Error
      "could not run #{position}: #{ex.message}"
    end

    # Without secrets the step inherits the outputs, which keeps terminals usable.
    private def with_output(& : IO, IO -> String?) : String?
      return yield @stdout, @stderr if @context.masker.empty?
      stdout = MaskedIO.new(@stdout, @context.masker)
      stderr = @stderr.same?(@stdout) ? stdout : MaskedIO.new(@stderr, @context.masker)
      begin
        yield stdout, stderr
      ensure
        stdout.finish
        stderr.finish unless stderr.same?(stdout)
      end
    end

    private def environment(step : Workflow::Step, exports : ExportFile) : Hash(String, String?)
      environment = @context.environment.dup
      environment.merge!(@job.workflow.env)
      environment.merge!(@exported)
      environment.merge!(step.env)
      environment["PACKAGER_PROJECT"] = @context.root
      environment["PACKAGER_NAME"] = @context.manifest.name
      environment["PACKAGER_VERSION"] = @context.manifest.version
      environment["PACKAGER_WORKFLOW"] = @job.name
      environment[ExportFile::VARIABLE] = exports.path
      environment
    end
  end
end
