require "json"
require "../system/systemd"

module Packager
  # The commits that a runner has tested, kept in a file across restarts.
  class RunnerState
    enum Result
      Passed
      Failed
    end

    # The last run for a branch.
    record Run, commit : String, result : Result, finished : Time do
      include JSON::Serializable
    end

    # Returns the last run for each branch.
    getter runs : Hash(String, Run)

    # Returns the path of the state file for the systemd unit *unit*.
    def self.path(unit : String) : String
      File.join(Systemd.base_directory("XDG_STATE_HOME", ".local/state"), "packager", "runners", "#{unit}.json")
    end

    # Returns the state stored at *path*, which is empty when the file is missing or damaged.
    def self.load(path : String) : self
      runs = File.exists?(path) ? Hash(String, Run).from_json(File.read(path)) : {} of String => Run
      new(path, runs)
    rescue JSON::ParseException
      new(path)
    end

    def initialize(@path : String, @runs = {} of String => Run)
    end

    # Returns the last run of *commit* for any branch.
    def find(commit : String) : Run?
      @runs.each_value.find { |run| run.commit == commit }
    end

    # Stores *run* as the last one for *branch*.
    def record(branch : String, run : Run) : Nil
      @runs[branch] = run
      Dir.mkdir_p(File.dirname(@path))
      # A crash must not leave half a file.
      temporary = "#{@path}.tmp"
      File.write(temporary, @runs.to_pretty_json + '\n')
      File.rename(temporary, @path)
    end
  end
end
