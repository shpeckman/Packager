require "../workflow/job_output"

module Packager
  # Reports progress, errors and results to the CI service that runs the job.
  abstract class Reporter
    # Returns a reporter for the CI service that runs this process, otherwise `nil`.
    #
    # Markers and annotations are written to *log*.
    def self.detect(log : IO = STDERR) : Reporter?
      if ENV["GITHUB_ACTIONS"]? == "true"
        GitHub.new(log)
      elsif ENV["GITLAB_CI"]? == "true"
        GitLab.new(log)
      end
    end

    def initialize(@log : IO = STDERR)
    end

    # Returns a reporter for the same service that writes to *log*.
    abstract def with_log(log : IO) : Reporter

    # Groups the log lines written by the block under *title*.
    abstract def group(title : String, & : ->) : Nil

    # Annotates the job with an error, where the service supports it.
    def error(message : String) : Nil
    end

    # Annotates the job with a warning, where the service supports it.
    def warning(message : String) : Nil
    end

    # Publishes the results of a build, where the service supports it.
    def publish(report : Report) : Nil
    end

    # CI services recognize markers only at the start of a line.
    private def put_line(line : String) : Nil
      log = @log
      if log.is_a?(JobOutput::Stream)
        log.put_line(line)
      else
        log.puts(line)
        log.flush
      end
    end
  end
end
