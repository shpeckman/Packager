require "./matrix"
require "./workflow"

module Packager
  # The jobs that running a workflow executes, in order.
  class WorkflowPlan
    # One run of a workflow's steps, with its matrix values filled in.
    record Job, name : String, label : String, workflow : Workflow, leg : Matrix::Leg do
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
    def initialize(workflows : Hash(String, Workflow), name : String)
      @jobs = Workflow.order(workflows, name).flat_map do |workflow_name|
        workflow = workflows[workflow_name]
        Matrix.legs(workflow.matrix).map do |leg|
          label = "#{workflow_name}#{Matrix.suffix(leg)}"
          Job.new(workflow_name, label, workflow.resolve(leg, "workflow #{label}"), leg)
        end
      end
    end
  end
end
