require "./container"
require "./job_log"
require "./job_runner"
require "./masker"
require "./step_process"
require "./workflow_plan"

module Packager
  # Runs the workflows of a manifest.
  class WorkflowRunner
    # How a job ended: `nil` for success, a failure message, or the exception that broke it off.
    private record Outcome, job : WorkflowPlan::Job, log : JobLog?, result : String | Exception | Nil

    # Steps whose executable is `packager` run *packager* instead.
    #
    # Steps receive *environment* below the variables of the manifest; a `nil`
    # value removes an inherited variable. Cancelling *cancellation* stops the
    # running steps. Up to *parallel* jobs run at once; with more than one, the
    # output of each job is written to *stdout* when the job ends. With
    # *container*, every step runs in a container. *inputs* are the values given
    # for the declared inputs of the workflows. Secrets that the environment lacks
    # come from *secrets*.
    def initialize(
      @root : String,
      @manifest : Manifest,
      @stdout : IO = STDOUT,
      @stderr : IO = STDERR,
      @reporter : Reporter? = nil,
      packager : String = Process.executable_path || "packager",
      environment : Hash(String, String?) = {} of String => String?,
      cancellation : Cancellation = Cancellation.new,
      @parallel : Int32 = 1,
      cache : CacheStore? = nil,
      @container : Container? = nil,
      @inputs : Hash(String, String) = {} of String => String,
      secrets : SecretStore? = nil,
    )
      @secrets = secrets || SecretStore.new(@root)
      raise Error.new("the number of parallel jobs must be at least 1") if @parallel < 1
      @context = JobRunner::Context.new(@root, @manifest, packager, environment, cancellation, cache: cache)
      @outcomes = Channel(Outcome).new
      @output_error = nil.as(IO::Error?)
    end

    # Runs the workflow *name* after the workflows it needs.
    #
    # Workflows that need a failed one are skipped. Raises `Error` with the
    # first failure once the others are done, or before any step when a secret
    # is not set, and `Interrupted` when cancelled.
    def run(name : String) : Nil
      pending = WorkflowPlan.new(@manifest.workflows, name, @inputs).jobs
      missing = load_secrets(pending)
      raise @secrets.missing(missing) unless missing.empty?
      # A missing command must not stop the run halfway.
      StepProcess.session_leader if pending.any?(&.steps.any?(&.timeout))
      if container = @container
        packager = @context.packager if pending.any?(&.steps.any?(&.packager?))
        container.open(packager, @stderr, @context.cancellation) do |session|
          @context = @context.copy_with(container: session)
          run(pending)
        end
      else
        run(pending)
      end
    end

    private def run(pending : Array(WorkflowPlan::Job)) : Nil
      buffered = @parallel > 1 && pending.size > 1
      # Jobs left per workflow; a workflow is done once it has no entry.
      unfinished = pending.map(&.name).tally
      failed = Set(String).new
      failure : String? = nil
      error : Exception? = nil
      running = 0

      begin
        loop do
          # Nobody could see what further jobs do.
          pending.clear if @output_error
          while running < @parallel && (job = take_ready(pending, unfinished))
            if blocker = job.workflow.needs.find { |need| failed.includes?(need) }
              announce("workflow #{job.label} skipped: #{blocker} did not succeed")
              failed << job.name
              finish(unfinished, job)
            else
              start(job, buffered)
              running += 1
            end
          end
          break if running == 0

          outcome = @outcomes.receive
          running -= 1
          finish(unfinished, outcome.job)
          show(outcome.log)
          case result = outcome.result
          when Exception
            error ||= result
            pending.clear
          when String
            failed << outcome.job.name
            if failure
              report(result)
            else
              failure = result
            end
          end
        end
      rescue ex
        # The caller may remove the project next, so no job may outlive this call.
        @context.cancellation.cancel(Signal::TERM) if running > 0
        running.times { @outcomes.receive.log.try(&.close) }
        raise ex
      end

      if error
        report(failure) if failure
        raise error
      end
      raise Error.new(failure) if failure
      if output_error = @output_error
        raise Error.new("could not write the output: #{output_error.os_error.try(&.message) || "unknown error"}")
      end
    end

    # Writes the steps that `#run` would execute, without running them.
    def preview(name : String) : Nil
      jobs = WorkflowPlan.new(@manifest.workflows, name, @inputs).jobs
      load_secrets(jobs)
      jobs.each do |job|
        job.steps.each_with_index do |step, index|
          command = Command.display(step.run.map { |argument| mask(argument) })
          @stdout << mask("#{job.position(index)}: #{command}")
          step.directory.try { |path| @stdout << mask(" (in #{path})") }
          @stdout << " (when " << step.condition.to_s.downcase << ')' unless step.condition.success?
          @stdout.puts
        end
      end
    end

    # Masks the secrets of *jobs* from now on and returns the names of those without a value.
    private def load_secrets(jobs : Array(WorkflowPlan::Job)) : Array(String)
      names = jobs.flat_map(&.workflow.secrets).uniq!
      environment = @context.environment
      values = {} of String => String
      names.each do |name|
        value = environment[name]?.presence || @secrets[name]?
        values[name] = value if value
      end
      @context = @context.copy_with(masker: Masker.new(values.values), secrets: values)
      names.reject { |name| values.has_key?(name) }
    end

    private def mask(text : String) : String
      @context.masker.mask(text)
    end

    # Removes and returns the first job whose needed workflows are done.
    private def take_ready(pending : Array(WorkflowPlan::Job), unfinished : Hash(String, Int32)) : WorkflowPlan::Job?
      index = pending.index { |job| job.workflow.needs.none? { |need| unfinished.has_key?(need) } }
      pending.delete_at(index) if index
    end

    private def finish(unfinished : Hash(String, Int32), job : WorkflowPlan::Job) : Nil
      left = unfinished[job.name] - 1
      left == 0 ? unfinished.delete(job.name) : (unfinished[job.name] = left)
    end

    private def start(job : WorkflowPlan::Job, buffered : Bool) : Nil
      log = nil
      if buffered
        announce("workflow #{job.label} started")
        log = JobLog.new
      end
      runner = JobRunner.new(@context, job, log || @stdout, log || @stderr, @reporter)
      spawn { @outcomes.send(Outcome.new(job, log, result_of(runner))) }
    end

    private def result_of(runner : JobRunner) : String | Exception | Nil
      runner.run
    rescue ex
      ex
    end

    # Only the fiber of `#run` writes logs, so the output of two jobs cannot mix.
    private def show(log : JobLog?) : Nil
      return unless log
      begin
        write { log.replay(@stdout) }
      ensure
        log.close
      end
    end

    private def announce(message : String) : Nil
      write do
        @stdout << mask(message) << '\n'
        @stdout.flush
      end
    end

    private def report(message : String) : Nil
      write do
        @stderr.puts("packager: #{message}")
        @reporter.try(&.error(message))
      end
    end

    # Remembers a failed write instead of raising, so that running jobs can finish.
    private def write(& : ->) : Nil
      yield
    rescue ex : IO::Error
      @output_error ||= ex
    end
  end
end
