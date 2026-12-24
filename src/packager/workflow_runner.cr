require "./job_runner"
require "./workflow_plan"

module Packager
  # Runs the workflows of a manifest.
  class WorkflowRunner
    # Steps whose executable is `packager` run *packager* instead.
    #
    # Steps receive *environment* below the variables of the manifest; a `nil`
    # value removes an inherited variable. Cancelling *cancellation* stops the
    # running step.
    def initialize(
      @root : String,
      @manifest : Manifest,
      @stdout : IO = STDOUT,
      @stderr : IO = STDERR,
      @github : GitHub? = nil,
      packager : String = Process.executable_path || "packager",
      environment : Hash(String, String?) = {} of String => String?,
      cancellation : Cancellation = Cancellation.new,
    )
      @context = JobRunner::Context.new(@root, @manifest, packager, environment, cancellation)
    end

    # Runs the workflow *name* after the workflows it needs.
    #
    # Workflows that need a failed one are skipped. Raises `Error` with the
    # first failure once the others are done, and `Interrupted` when cancelled.
    def run(name : String) : Nil
      failed = Set(String).new
      failure = nil
      WorkflowPlan.new(@manifest.workflows, name).jobs.each do |job|
        if blocker = job.workflow.needs.find { |need| failed.includes?(need) }
          @stdout.puts("workflow #{job.label} skipped: #{blocker} did not succeed")
          failed << job.name
          next
        end
        next unless message = JobRunner.new(@context, job, @stdout, @stderr, @github).run
        failed << job.name
        if failure
          @stderr.puts("packager: #{message}")
          @github.try(&.error(message))
        else
          failure = message
        end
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
  end
end
