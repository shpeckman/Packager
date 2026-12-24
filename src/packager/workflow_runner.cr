module Packager
  # Runs the workflows of a manifest.
  class WorkflowRunner
    # Steps whose executable is `packager` run *packager* instead.
    def initialize(
      @root : String,
      @manifest : Manifest,
      @stdout : IO = STDOUT,
      @stderr : IO = STDERR,
      @github : GitHub? = nil,
      @packager : String = Process.executable_path || "packager",
    )
    end

    # Runs the workflow *name* after the workflows it needs.
    #
    # Raises `Error` on the first failed step.
    def run(name : String) : Nil
      each_step(name) do |workflow_name, workflow, step, position|
        announce("#{position}: #{Command.display(step.run)}") do
          run_step(workflow_name, workflow, step, position)
        end
      end
    end

    # Writes the steps that `#run` would execute, without running them.
    def preview(name : String) : Nil
      each_step(name) do |_, _, step, position|
        directory = step.directory.try { |path| " (in #{path})" }
        @stdout.puts("#{position}: #{Command.display(step.run)}#{directory}")
      end
    end

    private def each_step(name : String, & : String, Workflow, Workflow::Step, String ->) : Nil
      Workflow.order(@manifest.workflows, name).each do |workflow_name|
        workflow = @manifest.workflows[workflow_name]
        workflow.steps.each_with_index do |step, index|
          position = "workflow #{workflow_name} step #{index + 1}/#{workflow.steps.size}"
          position += " (#{step.name})" unless step.name.empty?
          yield workflow_name, workflow, step, position
        end
      end
    end

    private def announce(title : String, & : ->) : Nil
      if github = @github
        github.group(title) { yield }
      else
        @stdout.puts(title)
        @stdout.flush
        yield
      end
    end

    private def run_step(workflow_name : String, workflow : Workflow, step : Workflow::Step, position : String) : Nil
      directory = step.directory.try { |path| File.join(@root, path) } || @root
      # Checked per step because an earlier step may create the directory.
      raise Error.new("#{position} directory not found: #{directory}") unless Dir.exists?(directory)
      command = step.run
      command = [@packager] + command[1..] if command.first == "packager"
      if failure = Command.stream(command, directory, environment(workflow_name, workflow, step), @stdout, @stderr)
        raise Error.new("#{position} failed with #{failure}: #{Command.display(step.run)}")
      end
    rescue ex : IO::Error
      raise Error.new("could not run #{position}: #{ex.message}")
    end

    private def environment(workflow_name : String, workflow : Workflow, step : Workflow::Step) : Hash(String, String)
      workflow.env.merge(step.env).merge({
        "PACKAGER_PROJECT"  => @root,
        "PACKAGER_NAME"     => @manifest.name,
        "PACKAGER_VERSION"  => @manifest.version,
        "PACKAGER_WORKFLOW" => workflow_name,
      })
    end
  end
end
