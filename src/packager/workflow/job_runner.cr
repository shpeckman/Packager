require "./cache_store"
require "../system/cancellation"
require "../system/command"
require "./container"
require "../error"
require "./export_file"
require "../ci/reporter"
require "./job_output"
require "../manifest/manifest"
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
      masker : Masker = Masker.new([] of String),
      secrets : Hash(String, String) = {} of String => String,
      cache : CacheStore? = nil,
      container : Container::Session? = nil

    @reporter : Reporter?

    # With *reporter*, steps are grouped and failures annotated for its CI service.
    def initialize(@context : Context, @job : WorkflowPlan::Job, stdout : IO, stderr : IO, reporter : Reporter?)
      @output = JobOutput.new(stdout, stderr, @context.masker)
      @reporter = reporter.try(&.with_log(@output.stdout))
    end

    # Whether a step with `continue-on-error` has failed.
    @tolerated = false

    # Runs the steps and returns the first failure that fails the job.
    #
    # Later failures and tolerated ones are only reported.
    def run : String?
      if (store = @context.cache) && (cache = @job.workflow.cache)
        begin
          entry = store.entry(@job.name, @job.leg, cache, @job.inputs)
        rescue ex : Error
          return mask("workflow #{@job.label} cache: #{ex.message}")
        end
        entry = restore(entry)
      end
      failure = ExportFile.open(@output.stderr) { |exports| run_steps(exports) }
      return failure if failure
      if entry && cache
        @context.container.try(&.reclaim(cache.directories.map { |directory| File.join(@context.root, directory) }))
        save(entry)
      end
      output_failure
    ensure
      @output.close
    end

    # Returns *entry* if the results of the job should be saved to it.
    private def restore(entry : CacheStore::Entry) : CacheStore::Entry?
      if directory = entry.occupied
        # Another job made it, so it is neither incomplete nor the result of this one.
        return log_cache("not used, because #{directory} exists already")
      end
      unless entry.restore(@context.cancellation)
        log_cache("nothing stored for this key yet")
        return entry
      end
      log_cache("restored")
      entry.prune
    rescue ex : Interrupted
      raise ex
    rescue ex : Error | IO::Error
      warn_cache(ex)
      entry if ex.is_a?(CacheStore::Damaged)
    end

    private def save(entry : CacheStore::Entry) : Nil
      # The failed step may have left a directory incomplete.
      return log_cache("not stored, because a step failed") if @tolerated
      log_cache("stored") if entry.save(@context.cancellation)
    rescue ex : Interrupted
      raise ex
    rescue ex : Error | IO::Error
      # An interrupt from the terminal also ends the copying command.
      @context.cancellation.check!
      warn_cache(ex)
    end

    private def log_cache(state : String) : Nil
      @output.stdout << mask("workflow #{@job.label} cache: #{state}") << '\n'
    end

    # A cache only saves time, so its problems do not fail the job.
    private def warn_cache(error : Exception) : Nil
      warn(mask("workflow #{@job.label} cache: #{error.message}"))
    end

    private def run_steps(exports : ExportFile) : String?
      failure = nil
      @job.steps.each_with_index do |step, index|
        failure ||= output_failure
        next unless step.condition.met?(!failure.nil?)
        @context.cancellation.check!
        position = @job.position(index)
        message = announce(mask("#{position}: #{display(step)}")) do
          # Printing the title may have failed.
          failure ||= output_failure
          run_step(step, position, exports) if step.condition.met?(!failure.nil?)
        end
        next unless message
        message = mask(message)
        if step.continue_on_error?
          @tolerated = true
          warn("#{message} (continuing)")
        elsif failure
          report(message)
        else
          failure = message
        end
      end
      failure || output_failure
    end

    # Output that got lost fails the job, even if every step succeeded.
    private def output_failure : String?
      return unless error = @output.failure
      "could not write the output of workflow #{@job.label}: #{reason(error)}"
    end

    private def announce(title : String, & : -> String?) : String?
      if reporter = @reporter
        failure = nil
        reporter.group(title) { failure = yield }
        failure
      else
        @output.stdout << "#{title}\n"
        yield
      end
    end

    private def warn(message : String) : Nil
      @output.stderr << "packager: #{message}\n"
      @reporter.try(&.warning(message))
    end

    private def report(message : String) : Nil
      @output.stderr << "packager: #{message}\n"
      @reporter.try(&.error(message))
    end

    # The message of the exception would quote the command without masking it.
    private def reason(error : IO::Error) : String
      error.os_error.try(&.message) || "unknown error"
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
      failure = execute(step, directory, exports)
      failure = "#{position} #{failure}: #{display(step)}" if failure
      # A failed step exports too, so that later cleanup steps see its variables.
      begin
        exports.collect(@job.workflow.secrets)
      rescue ex : Error
        failure = failure ? "#{failure}; #{ex.message}" : "#{position} #{ex.message}"
      end
      failure
    rescue ex : IO::Error
      "could not run #{position}: #{display(step)}: #{reason(ex)}"
    end

    private def execute(step : Workflow::Step, directory : String, exports : ExportFile) : String?
      environment = environment(step, exports)
      limit = step.timeout.try(&.seconds)
      if container = @context.container
        container.run(
          command(step, Container::EXECUTABLE), directory, environment, @job.workflow.secrets,
          exports.path, @output, limit, @context.cancellation
        )
      else
        StepProcess.run(command(step, @context.packager), directory, environment, @output, limit, @context.cancellation)
      end
    end

    private def command(step : Workflow::Step, packager : String) : Array(String)
      step.packager? ? [packager] + step.run[1..] : step.run
    end

    private def environment(step : Workflow::Step, exports : ExportFile) : Hash(String, String?)
      environment = @context.environment.dup
      # Only the declared ones: other workflows of the run may need more.
      @job.workflow.secrets.each { |name| environment[name] = @context.secrets[name] }
      environment.merge!(@job.workflow.env)
      environment.merge!(exports.variables)
      environment.merge!(step.env)
      environment["PACKAGER_PROJECT"] = @context.root
      environment["PACKAGER_NAME"] = @context.manifest.name
      environment["PACKAGER_VERSION"] = @context.manifest.version
      environment["PACKAGER_WORKFLOW"] = @job.name
      environment[ExportFile::VARIABLE] = exports.prepare
      environment
    end
  end
end
