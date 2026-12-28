require "../error"
require "../system/cancellation"
require "../workflow/job_output"
require "../workflow/masker"
require "../workflow/step_process"

module Packager
  # Runs a command that gets secrets in its environment.
  module MaskedCommand
    # Runs *command* in *directory*, without a shell, and masks *secrets* in its output.
    #
    # Raises `Error`, in which *label* names the command, when it fails, and
    # `Interrupted` when cancelled.
    def self.run(command : Array(String), directory : String, secrets : Hash(String, String), label : String, stdout : IO, stderr : IO, cancellation : Cancellation) : Nil
      masker = Masker.new(secrets.values)
      shown = Command.display(command.map { |argument| masker.mask(argument) })
      environment = {} of String => String?
      environment.merge!(secrets)
      output = JobOutput.new(stdout, stderr, masker)
      begin
        failure = StepProcess.run(command, directory, environment, output, nil, cancellation)
      ensure
        output.close
      end
      raise Error.new("#{label} #{failure}: #{shown}") if failure
    rescue ex : IO::Error
      # The message of the exception could quote a secret.
      raise Error.new("could not run #{label}: #{ex.os_error.try(&.message) || "unknown error"}")
    end
  end
end
