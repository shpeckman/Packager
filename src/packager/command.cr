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

    def self.run(command : String, args : Array(String), chdir : String? = nil, input : IO? = nil, env : Process::Env = nil, stdout : IO? = nil) : Result
      captured = IO::Memory.new
      error = IO::Memory.new
      status = Process.run(
        command,
        args,
        chdir: chdir,
        env: env,
        input: input || Process::Redirect::Close,
        output: stdout || captured,
        error: error
      )
      text = stdout ? "" : captured.to_s
      errors = error.to_s
      combined = errors.empty? ? text : (text.empty? ? errors : "#{text}\n#{errors}")
      Result.new(combined, status)
    rescue ex : IO::Error
      raise Error.new("could not run #{command}: #{ex.message}")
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
