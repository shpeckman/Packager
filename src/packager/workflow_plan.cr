require "./workflow"

module Packager
  # The jobs that running a workflow executes, in order.
  class WorkflowPlan
    # One run of a workflow's steps.
    record Job, name : String, label : String, workflow : Workflow, steps : Array(Workflow::Step) do
      # Returns how messages refer to the step at *index*.
      def position(index : Int32) : String
        step_name = steps[index].name
        position = "workflow #{label} step #{index + 1}/#{steps.size}"
        step_name.empty? ? position : "#{position} (#{step_name})"
      end
    end

    getter jobs : Array(Job)

    # Plans the workflow *name* after the workflows it needs.
    def initialize(workflows : Hash(String, Workflow), name : String)
      @jobs = Workflow.order(workflows, name).map do |workflow_name|
        workflow = workflows[workflow_name]
        Job.new(workflow_name, workflow_name, workflow, workflow.steps)
      end
    end
  end
end
