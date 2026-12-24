require "../error"
require "./exported_environment"
require "../system/temporary_directory"

module Packager
  # Owns the files through which the steps of one job export environment variables.
  #
  # Every step gets a new file, so a step that breaks its own cannot affect others.
  #
  # :nodoc:
  class ExportFile
    # Environment variable that tells a step where the file is.
    VARIABLE = "PACKAGER_ENV"

    # Limit for one file and for all variables of a job, in bytes. Linux
    # refuses to start programs with a much larger environment.
    MAXIMUM_SIZE = 1024 * 1024

    # The variables exported so far.
    getter variables = {} of String => String

    # Returns the file of the current step.
    getter path : String

    # Yields with a private temporary directory, which is removed afterwards.
    def self.open(stderr : IO = STDERR, & : ExportFile -> T) : T forall T
      directory = TemporaryDirectory.create("packager-env")
      begin
        yield new(directory)
      ensure
        TemporaryDirectory.remove(directory, stderr)
      end
    end

    protected def initialize(@directory : String)
      @count = 0
      @path = ""
    end

    # Creates an empty file for the next step and returns its path.
    def prepare : String
      @count += 1
      # A step may have made the directory read-only.
      File.chmod(@directory, 0o700)
      @path = File.join(@directory, "env-#{@count}")
      File.write(@path, "", perm: 0o600)
      @path
    end

    # Adds the variables in the file of the current step to `#variables`.
    #
    # Raises `Error` and adds none when the content is malformed, too large, or
    # replaces one of *secrets*.
    def collect(secrets : Enumerable(String)) : Nil
      merged = variables.merge(ExportedEnvironment.parse(read, secrets))
      size = merged.sum(0_i64) { |name, value| name.bytesize.to_i64 + value.bytesize + 2 }
      raise Error.new("#{VARIABLE} exceeds 1 MiB of variables in one job") if size > MAXIMUM_SIZE
      @variables = merged
    end

    private def read : String
      # A step may have deleted or replaced the file, which exports nothing.
      return "" unless File.file?(@path)
      File.open(@path) do |file|
        content = IO::Memory.new
        # Reads one byte more than allowed instead of trusting the file size.
        IO.copy(file, content, MAXIMUM_SIZE + 1)
        raise Error.new("#{VARIABLE} is larger than 1 MiB") if content.size > MAXIMUM_SIZE
        content.to_s
      end
    rescue ex : IO::Error
      raise Error.new("could not read #{VARIABLE}: #{ex.os_error.try(&.message) || "unknown error"}")
    end
  end
end
