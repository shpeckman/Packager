require "./cancellation"
require "./process_tree"
require "../error"

module Packager
  # Runs external archive tools and captures their diagnostics.
  module Command
    ARCHIVE_ENV = {
      "TAR_OPTIONS" => nil,
      "GZIP"        => nil,
      "ZIPOPT"      => nil,
      "UNZIP"       => nil,
      "ZIPINFO"     => nil,
      "TZ"          => "UTC",
      "LC_ALL"      => "C",
    }

    # Stands in for "no limit" in `select`.
    private UNLIMITED = 3650.days

    # Time to wait for the end of killed processes.
    private KILL_PATIENCE = 1.second

    record Result, output : String, status : Process::Status

    # Raised when a command exceeds its time limit.
    class TimedOut < Error
    end

    # Runs *command* and returns its output and status.
    #
    # Raises `TimedOut` when it takes longer than *limit*, and `Interrupted`
    # when *cancellation* is cancelled; the command is killed then.
    def self.run(command : String, args : Array(String), chdir : String? = nil, input : IO? = nil, env : Process::Env = nil, stdout : IO? = nil, limit : Time::Span? = nil, cancellation : Cancellation? = nil) : Result
      captured = IO::Memory.new
      error = IO::Memory.new
      process = Process.new(
        command,
        args,
        chdir: chdir,
        env: env,
        input: input || Process::Redirect::Close,
        output: stdout || captured,
        error: error
      )
      status = limit || cancellation ? wait(process, command, limit, cancellation || Cancellation.new) : process.wait
      text = stdout ? "" : captured.to_s
      errors = error.to_s
      combined = errors.empty? ? text : (text.empty? ? errors : "#{text}\n#{errors}")
      Result.new(combined, status)
    rescue ex : IO::Error
      raise Error.new("could not run #{command}: #{ex.message}")
    end

    private def self.wait(process : Process, command : String, limit : Time::Span?, cancellation : Cancellation) : Process::Status
      finished = Channel(Process::Status).new(1)
      spawn { finished.send(process.wait) }
      select
      when status = finished.receive
        status
      when cancellation.channel.receive?
        kill(process)
        finished.receive
        raise Interrupted.new(cancellation.signal || Signal::TERM)
      when timeout(limit || UNLIMITED)
        kill(process)
        raise TimedOut.new("#{command} did not finish within #{limit.try(&.total_seconds.to_i)} seconds")
      end
    end

    # Kills *process* with its children, which could keep its output open.
    private def self.kill(process : Process) : Nil
      ProcessTree.new(process.pid, grouped: false).stop(Signal::KILL, KILL_PATIENCE)
    end

    # Returns `nil` for a successful *status*, otherwise its exit status or signal as text.
    def self.failure(status : Process::Status) : String?
      return if status.success?
      return "status #{status.exit_code}" if status.normal_exit?
      # Newer Crystal deprecates `exit_signal`, older releases lack `exit_signal?`.
      {% if Process::Status.has_method?(:exit_signal?) %}
        "signal #{status.exit_signal? || "unknown"}"
      {% else %}
        "signal #{status.exit_signal}"
      {% end %}
    end

    # Returns *command* with every argument quoted.
    def self.display(command : Array(String)) : String
      command.map(&.inspect).join(' ')
    end

    def self.run!(command : String, args : Array(String), chdir : String? = nil, input : IO? = nil, env : Process::Env = nil, stdout : IO? = nil, cancellation : Cancellation? = nil) : String
      result = run(command, args, chdir, input, env, stdout, cancellation: cancellation)
      if failure = failure(result.status)
        detail = result.output.strip
        message = "#{command} failed with #{failure}"
        message += ":\n#{detail}" unless detail.empty?
        raise Error.new(message)
      end
      result.output
    end
  end
end
