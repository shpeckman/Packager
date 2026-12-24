require "random/secure"
require "../workflow/job_output"

module Packager
  # Reports errors and results to a GitHub Actions job.
  class GitHub
    # Returns a reporter inside a GitHub Actions job, otherwise `nil`.
    #
    # Annotations are written to *log*.
    def self.detect(log : IO = STDERR) : GitHub?
      new(log) if ENV["GITHUB_ACTIONS"]? == "true"
    end

    def initialize(@log : IO = STDERR)
    end

    # Writes *message* as an error annotation.
    def error(message : String) : Nil
      put_line("::error title=packager::#{escape(message)}")
    end

    # Writes *message* as a warning annotation.
    def warning(message : String) : Nil
      put_line("::warning title=packager::#{escape(message)}")
    end

    # Yields between the markers of a collapsible log group called *title*.
    def group(title : String, & : ->) : Nil
      put_line("::group::#{escape(title)}")
      begin
        yield
      ensure
        put_line("::endgroup::")
      end
    end

    # Appends *report* to the step outputs and the job summary.
    #
    # Sets the outputs `name`, `version` and `artifacts`, which holds one absolute path per line.
    # Also sets `install_script` to the path of the generated `install.sh`, if the build wrote one.
    def publish(report : Report) : Nil
      append("GITHUB_OUTPUT") { |io| write_outputs(io, report) }
      append("GITHUB_STEP_SUMMARY") { |io| write_summary(io, report) }
    end

    # GitHub recognizes commands only at the start of a line.
    private def put_line(line : String) : Nil
      log = @log
      if log.is_a?(JobOutput::Stream)
        log.put_line(line)
      else
        log.puts(line)
        log.flush
      end
    end

    private def append(variable : String, & : IO ->) : Nil
      path = ENV[variable]?
      return if path.nil? || path.empty?
      File.open(path, "a") { |file| yield file }
    end

    private def write_outputs(io : IO, report : Report) : Nil
      outputs = {
        "name"      => report.name,
        "version"   => report.version,
        "artifacts" => report.artifacts.map(&.path).join('\n'),
      }
      report.install_script.try { |path| outputs["install_script"] = path }
      outputs.each do |name, value|
        # A random delimiter keeps values from ending their own block.
        delimiter = "packager-#{Random::Secure.hex(16)}"
        io << name << "<<" << delimiter << '\n' << value << '\n' << delimiter << '\n'
      end
    end

    private def write_summary(io : IO, report : Report) : Nil
      io << "### " << report.name << ' ' << report.version << "\n\n"
      io << "| Artifact | Bytes | SHA-256 |\n| --- | ---: | --- |\n"
      report.artifacts.each do |artifact|
        io << "| `" << File.basename(artifact.path) << "` | " << artifact.bytes << " | `" << artifact.sha256 << "` |\n"
      end
      io << '\n'
    end

    # `%` goes first, otherwise it would escape the other replacements.
    private def escape(message : String) : String
      message.gsub('%', "%25").gsub('\r', "%0D").gsub('\n', "%0A")
    end
  end
end
