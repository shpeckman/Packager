require "./error"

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

    record Result, output : String, status : Process::Status

    # Raised when a command exceeds its time limit.
    class TimedOut < Error
    end

    # Runs *command* and returns its output and status.
    #
    # Raises `TimedOut` when it takes longer than *limit*; the command is killed then.
    def self.run(command : String, args : Array(String), chdir : String? = nil, input : IO? = nil, env : Process::Env = nil, stdout : IO? = nil, limit : Time::Span? = nil) : Result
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
      status = limit ? wait(process, command, limit) : process.wait
      text = stdout ? "" : captured.to_s
      errors = error.to_s
      combined = errors.empty? ? text : (text.empty? ? errors : "#{text}\n#{errors}")
      Result.new(combined, status)
    rescue ex : IO::Error
      raise Error.new("could not run #{command}: #{ex.message}")
    end

    private def self.wait(process : Process, command : String, limit : Time::Span) : Process::Status
      finished = Channel(Process::Status).new(1)
      spawn { finished.send(process.wait) }
      select
      when status = finished.receive
        status
      when timeout(limit)
        begin
          process.signal(Signal::KILL)
        rescue RuntimeError
          # It ended in the meantime.
        end
        raise TimedOut.new("#{command} did not finish within #{limit.total_seconds.to_i} seconds")
      end
    end

    # Runs *command* with its output streamed to *stdout* and *stderr*.
    #
    # Returns `nil` on success, otherwise the exit status or signal as text.
    def self.stream(command : Array(String), chdir : String, env : Process::Env, stdout : IO, stderr : IO) : String?
      status = Process.run(
        command.first,
        command[1..],
        chdir: chdir,
        env: env,
        input: Process::Redirect::Close,
        output: stdout,
        error: stderr
      )
      failure(status)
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

    def self.run!(command : String, args : Array(String), chdir : String? = nil, input : IO? = nil, env : Process::Env = nil, stdout : IO? = nil) : String
      result = run(command, args, chdir, input, env, stdout)
      unless result.status.success?
        detail = result.output.strip
        message = "#{command} failed with status #{result.status.exit_code}"
        message += ":\n#{detail}" unless detail.empty?
        raise Error.new(message)
      end
      result.output
    end
  end
end
