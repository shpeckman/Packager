require "file_utils"
require "./error"
require "./exported_environment"

module Packager
  # Owns the file through which the steps of one job export environment variables.
  #
  # :nodoc:
  class ExportFile
    # Environment variable that tells a step where the file is.
    VARIABLE = "PACKAGER_ENV"

    getter path : String

    # Yields an empty file in a private temporary directory, which is removed afterwards.
    def self.open(& : ExportFile -> T) : T forall T
      directory = File.tempname("packager-env", "")
      Dir.mkdir(directory, 0o700)
      begin
        yield new(File.join(directory, "env"))
      ensure
        FileUtils.rm_rf(directory)
      end
    end

    private def initialize(@path : String)
      clear
    end

    # Returns the variables written since the last call and empties the file.
    #
    # Raises `Error` when the content is malformed or replaces one of *secrets*.
    def take(secrets : Enumerable(String)) : Hash(String, String)
      # A step may have deleted or replaced the file, which exports nothing.
      content = File.file?(@path) ? File.read(@path) : ""
      clear
      ExportedEnvironment.parse(content, secrets)
    rescue ex : IO::Error
      raise Error.new("could not read #{VARIABLE}: #{ex.message}")
    end

    private def clear : Nil
      FileUtils.rm_rf(@path)
      File.write(@path, "", perm: 0o600)
    end
  end
end
