require "./job_log"
require "./job_runner"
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
    # output of each job is written to *stdout* when the job ends.
    def initialize(
      @root : String,
      @manifest : Manifest,
      @stdout : IO = STDOUT,
      @stderr : IO = STDERR,
      @github : GitHub? = nil,
      packager : String = Process.executable_path || "packager",
      environment : Hash(String, String?) = {} of String => String?,
      cancellation : Cancellation = Cancellation.new,
      @parallel : Int32 = 1,
    )
      raise Error.new("the number of parallel jobs must be at least 1") if @parallel < 1
      @context = JobRunner::Context.new(@root, @manifest, packager, environment, cancellation)
      @outcomes = Channel(Outcome).new
    end

    # Runs the workflow *name* after the workflows it needs.
    #
    # Workflows that need a failed one are skipped. Raises `Error` with the
    # first failure once the others are done, and `Interrupted` when cancelled.
    def run(name : String) : Nil
      pending = WorkflowPlan.new(@manifest.workflows, name).jobs
      buffered = @parallel > 1 && pending.size > 1
      # Jobs left per workflow; a workflow is done once it has no entry.
      unfinished = pending.map(&.name).tally
      failed = Set(String).new
      failure : String? = nil
      error : Exception? = nil
      running = 0

      begin
        loop do
          while running < @parallel && (job = take_ready(pending, unfinished))
            if blocker = job.workflow.needs.find { |need| failed.includes?(need) }
              @stdout.puts("workflow #{job.label} skipped: #{blocker} did not succeed")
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
    end

    # Writes the steps that `#run` would execute, without running them.
    def preview(name : String) : Nil
      WorkflowPlan.new(@manifest.workflows, name).jobs.each do |job|
        job.steps.each_with_index do |step, index|
          @stdout << job.position(index) << ": " << Command.display(step.run)
          step.directory.try { |path| @stdout << " (in " << path << ')' }
          @stdout << " (when " << step.condition.to_s.downcase << ')' unless step.condition.success?
          @stdout.puts
        end
      end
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
        @stdout.puts("workflow #{job.label} started")
        @stdout.flush
        log = JobLog.new
      end
      runner =
        if log
          JobRunner.new(@context, job, log.writer, log.writer, @github && GitHub.new(log.writer))
        else
          JobRunner.new(@context, job, @stdout, @stderr, @github)
        end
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
        log.replay(@stdout)
      ensure
        log.close
      end
    end

    private def report(message : String) : Nil
      @stderr.puts("packager: #{message}")
      @github.try(&.error(message))
    end
  end
end
