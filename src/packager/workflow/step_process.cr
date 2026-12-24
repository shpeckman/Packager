require "../system/cancellation"
require "../system/command"
require "../error"
require "./job_output"
require "../system/process_tree"

module Packager
  # :nodoc:
  #
  # Runs one workflow step with an optional time limit.
  #
  # Steps with a time limit run in their own session, so that stopping them
  # also reaches processes that have lost their parent. Other steps stay in the
  # session of the caller and keep its terminal.
  class StepProcess
    # Time between the polite signal and SIGKILL.
    GRACE = 5.seconds

    # Time to react to Ctrl-C, which the terminal sends to the steps as well,
    # before Packager repeats the signal.
    TERMINAL_DELAY = 2.seconds

    # Stands in for "no limit" in `select`.
    UNLIMITED = 3650.days

    # Returns `nil` on success, otherwise what went wrong, such as
    # `failed with status 1`. Raises `Interrupted` after a cancellation.
    def self.run(command : Array(String), chdir : String, env : Hash(String, String?), output : JobOutput, limit : Time::Span?, cancellation : Cancellation) : String?
      new(command, chdir, env, limit, cancellation).run(output)
    end

    # Returns the program that starts a step in its own session, and raises
    # when it is not installed.
    def self.session_leader : String
      Process.find_executable("setsid") || raise Error.new("step timeouts need the setsid command from util-linux")
    end

    @grouped : Bool

    def initialize(command : Array(String), @chdir : String, @env : Hash(String, String?), @limit : Time::Span?, @cancellation : Cancellation)
      executable = resolve(command.first)
      @grouped = !@limit.nil? && !executable.nil?
      @command = executable && (@grouped || @env.has_key?("PATH")) ? [executable] + command[1..] : command
      @command = [StepProcess.session_leader] + @command if @grouped
      @exited = Channel(Process::Status).new(1)
    end

    def run(output : JobOutput) : String?
      @cancellation.check!
      output.connect do |stdout, stderr|
        process = Process.new(@command.first, @command[1..], env: @env, chdir: @chdir,
          input: Process::Redirect::Close, output: stdout, error: stderr)
        # Only the step may hold the pipes open from here on.
        output.release
        supervise(process)
      end
    end

    private def supervise(process : Process) : String?
      exited = @exited
      spawn { exited.send(process.wait) }
      select
      when status = @exited.receive
        # Ctrl-C reaches the step as well, and it may exit first.
        Fiber.yield
        @cancellation.check!
        Command.failure(status).try { |failure| "failed with #{failure}" }
      when @cancellation.channel.receive?
        signal = @cancellation.signal || Signal::TERM
        from_terminal = !@grouped && (signal.int? || signal.quit?) && ProcessTree.foreground?
        stop(process, signal, from_terminal ? TERMINAL_DELAY : Time::Span.zero)
        raise Interrupted.new(signal)
      when timeout(@limit || UNLIMITED)
        stop(process, Signal::TERM)
        seconds = @limit.try(&.total_seconds.to_i)
        "timed out after #{seconds} second#{"s" unless seconds == 1}"
      end
    end

    # Stops the step and the processes it has started.
    private def stop(process : Process, signal : Signal, delay : Time::Span = Time::Span.zero) : Nil
      ProcessTree.new(process.pid, @grouped).stop(signal, GRACE, delay)
      @exited.receive
    end

    # The PATH of the step comes first; the one of Packager is the fallback.
    private def resolve(name : String) : String?
      path = @env["PATH"]?
      found = Process.find_executable(name, path, @chdir) if path
      found || Process.find_executable(name, ENV["PATH"]?, @chdir)
    end
  end
end
