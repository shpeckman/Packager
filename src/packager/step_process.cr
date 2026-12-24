require "./cancellation"
require "./command"
require "./error"

module Packager
  # :nodoc:
  #
  # Runs one workflow step with an optional time limit.
  #
  # Steps with a time limit run in their own session, so that stopping them
  # also reaches the processes they started. Other steps stay in the session of
  # the caller and keep its terminal.
  class StepProcess
    # Time between the polite signal and SIGKILL.
    GRACE = 5.seconds

    # Time that background processes may hold the output open after a step.
    DRAIN = 2.seconds

    # Stands in for "no limit" in `select`.
    UNLIMITED = 3650.days

    # Copies one pipe to an `IO` that a child process cannot inherit.
    private class Relay
      getter writer : IO::FileDescriptor

      def initialize(target : IO)
        @reader, @writer = IO.pipe
        @done = Channel(Nil).new(1)
        reader = @reader
        done = @done
        spawn do
          IO.copy(reader, target)
        rescue IO::Error
          # The reader was closed because a background process kept the pipe.
        ensure
          done.send(nil)
        end
      end

      def finish : Nil
        select
        when @done.receive
        when timeout(DRAIN)
          @reader.close
          @done.receive
        end
        @reader.close
      end
    end

    # Returns `nil` on success, otherwise what went wrong, such as
    # `failed with status 1`. Raises `Interrupted` after a cancellation.
    def self.run(command : Array(String), chdir : String, env : Hash(String, String?), stdout : IO, stderr : IO, limit : Time::Span?, cancellation : Cancellation) : String?
      new(command, chdir, env, limit, cancellation).run(stdout, stderr)
    end

    @grouped : Bool

    def initialize(command : Array(String), @chdir : String, @env : Hash(String, String?), @limit : Time::Span?, @cancellation : Cancellation)
      executable = resolve(command.first)
      @grouped = !@limit.nil? && !executable.nil?
      @command = executable && (@grouped || @env.has_key?("PATH")) ? [executable] + command[1..] : command
      @command = [session_leader] + @command if @grouped
      @exited = Channel(Process::Status).new(1)
    end

    def run(stdout : IO, stderr : IO) : String?
      @cancellation.check!
      stdout.flush
      stderr.flush
      output = relay(stdout)
      # One pipe keeps the order of lines when both streams end up together.
      errors = stdout.same?(stderr) ? output : relay(stderr)
      begin
        process = Process.new(@command.first, @command[1..], env: @env, chdir: @chdir,
          input: Process::Redirect::Close,
          output: output ? output.writer : stdout.as(IO::FileDescriptor),
          error: errors ? errors.writer : stderr.as(IO::FileDescriptor))
      ensure
        relays = [output, errors].compact.uniq!(&.object_id)
        relays.each(&.writer.close)
        relays.each(&.finish) unless process
      end
      begin
        supervise(process)
      ensure
        relays.each(&.finish)
      end
    end

    private def relay(target : IO) : Relay?
      Relay.new(target) unless target.is_a?(IO::FileDescriptor)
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
        # A terminal sends SIGINT to steps in its own session by itself.
        stop(process, @grouped || !signal.int? ? signal : nil)
        raise Interrupted.new(signal)
      when timeout(@limit || UNLIMITED)
        stop(process, Signal::TERM)
        seconds = @limit.try(&.total_seconds.to_i)
        "timed out after #{seconds} second#{"s" unless seconds == 1}"
      end
    end

    # Waits for the step, and with a session of its own also for the processes
    # it left behind, then kills what remains.
    private def stop(process : Process, signal : Signal?) : Nil
      target = @grouped ? -process.pid : process.pid
      kill(target, signal) if signal
      exited = false
      select
      when @exited.receive
        exited = true
      when timeout(GRACE)
      end
      if @grouped
        20.times do
          break unless exited && alive?(target)
          sleep 50.milliseconds
        end
        kill(target, Signal::KILL)
      elsif !exited
        kill(target, Signal::KILL)
      end
      @exited.receive unless exited
    end

    private def kill(target : Int, signal : Signal) : Nil
      LibC.kill(LibC::PidT.new(target), signal.value)
    end

    private def alive?(target : Int) : Bool
      LibC.kill(LibC::PidT.new(target), 0) == 0
    end

    # The PATH of the step comes first; the one of Packager is the fallback.
    private def resolve(name : String) : String?
      path = @env["PATH"]?
      found = Process.find_executable(name, path, @chdir) if path
      found || Process.find_executable(name, ENV["PATH"]?, @chdir)
    end

    private def session_leader : String
      Process.find_executable("setsid") || raise Error.new("step timeouts need the setsid command from util-linux")
    end
  end
end
