require "./input"
require "./matrix"
require "./placeholders"
require "./workflow"

module Packager
  # The jobs that running a workflow executes, in order.
  class WorkflowPlan
    # One run of a workflow's steps, with its matrix and input values filled in.
    record Job, name : String, label : String, workflow : Workflow, leg : Matrix::Leg,
      inputs : Hash(String, String) = {} of String => String do
      # Returns the steps to run.
      def steps : Array(Workflow::Step)
        workflow.steps
      end

      # Returns how messages refer to the step at *index*.
      def position(index : Int32) : String
        step_name = steps[index].name
        position = "workflow #{label} step #{index + 1}/#{steps.size}"
        step_name.empty? ? position : "#{position} (#{step_name})"
      end
    end

    getter jobs : Array(Job)

    # Plans the workflow *name* after the workflows it needs, one job per matrix combination.
    #
    # *given* holds input values by name; every planned workflow that declares
    # the input receives the value. Raises `Error` when a required input is
    # missing, no planned workflow declares a given one, or a value breaks a
    # rule for steps.
    def initialize(workflows : Hash(String, Workflow), name : String, given : Hash(String, String) = {} of String => String)
      order = Workflow.order(workflows, name)
      given.each_key do |input|
        next if order.any? { |workflow_name| workflows[workflow_name].inputs.has_key?(input) }
        raise Error.new("workflow #{name} has no input #{input.inspect}")
      end
      @jobs = order.flat_map { |workflow_name| plan(workflow_name, workflows[workflow_name], given) }
    end

    private def plan(name : String, workflow : Workflow, given : Hash(String, String)) : Array(Job)
      inputs = Workflow::Input.values(workflow.inputs, given, "workflow #{name}")
      Matrix.legs(workflow.matrix).map do |leg|
        label = "#{name}#{Matrix.suffix(leg)}"
        resolved = workflow.resolve(Placeholders.new(leg, inputs), "workflow #{label}")
        resolved.validate_steps!("workflow #{label}")
        Job.new(name, label, resolved, leg, inputs)
      end
    end
  end
end
