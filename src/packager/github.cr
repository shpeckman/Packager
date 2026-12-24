require "random/secure"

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
      @log.puts("::error title=packager::#{escape(message)}")
    end

    # Writes *message* as a warning annotation.
    def warning(message : String) : Nil
      @log.puts("::warning title=packager::#{escape(message)}")
    end

    # Yields between the markers of a collapsible log group called *title*.
    def group(title : String, & : ->) : Nil
      @log.puts("::group::#{escape(title)}")
      @log.flush
      begin
        yield
      ensure
        @log.puts("::endgroup::")
        @log.flush
      end
    end

    # Appends *report* to the step outputs and the job summary.
    #
    # Sets the outputs `name`, `version` and `artifacts`, which holds one absolute path per line.
    def publish(report : Report) : Nil
      append("GITHUB_OUTPUT") { |io| write_outputs(io, report) }
      append("GITHUB_STEP_SUMMARY") { |io| write_summary(io, report) }
    end

    private def append(variable : String, & : IO ->) : Nil
      path = ENV[variable]?
      return if path.nil? || path.empty?
      File.open(path, "a") { |file| yield file }
    end

    private def write_outputs(io : IO, report : Report) : Nil
      {
        "name"      => report.name,
        "version"   => report.version,
        "artifacts" => report.artifacts.map(&.path).join('\n'),
      }.each do |name, value|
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
