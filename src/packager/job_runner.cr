require "./cancellation"
require "./command"
require "./error"
require "./github"
require "./manifest"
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
      cancellation : Cancellation

    def initialize(
      @context : Context,
      @job : WorkflowPlan::Job,
      @stdout : IO,
      @stderr : IO,
      @github : GitHub?,
    )
    end

    # Runs the steps and returns the first failure that fails the job.
    #
    # Later failures and tolerated ones are only reported.
    def run : String?
      failure = nil
      @job.steps.each_with_index do |step, index|
        next unless step.condition.met?(!failure.nil?)
        @context.cancellation.check!
        position = @job.position(index)
        next unless message = announce("#{position}: #{Command.display(step.run)}") { run_step(step, position) }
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

    private def run_step(step : Workflow::Step, position : String) : String?
      directory = step.directory.try { |path| File.join(@context.root, path) } || @context.root
      # Checked per step because an earlier step may create the directory.
      return "#{position} directory not found: #{directory}" unless Dir.exists?(directory)
      command = step.run
      command = [@context.packager] + command[1..] if command.first == "packager"
      failure = StepProcess.run(
        command, directory, environment(step), @stdout, @stderr,
        step.timeout.try(&.seconds), @context.cancellation
      )
      "#{position} #{failure}: #{Command.display(step.run)}" if failure
    rescue ex : IO::Error
      "could not run #{position}: #{ex.message}"
    end

    private def environment(step : Workflow::Step) : Hash(String, String?)
      environment = @context.environment.dup
      environment.merge!(@job.workflow.env)
      environment.merge!(step.env)
      environment["PACKAGER_PROJECT"] = @context.root
      environment["PACKAGER_NAME"] = @context.manifest.name
      environment["PACKAGER_VERSION"] = @context.manifest.version
      environment["PACKAGER_WORKFLOW"] = @job.name
      environment
    end
  end
end
