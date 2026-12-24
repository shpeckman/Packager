require "json"

module Packager
  # Renders the artifacts of one build as text or JSON.
  struct Report
    getter name : String
    getter version : String
    getter artifacts : Array(Builder::Artifact)

    # Returns the path of the generated `install.sh`, or `nil` if the build wrote none.
    getter install_script : String?

    # Returns the shell command that installs the latest release, or `nil` without an `#install_script`.
    getter install_command : String?

    def initialize(manifest : Manifest, @artifacts : Array(Builder::Artifact), @install_script : String? = nil)
      @name = manifest.name
      @version = manifest.version
      repository = manifest.repository
      @install_command = InstallScript.command(repository) if @install_script && repository
    end

    # Writes the report to *io*, as one JSON document when *json* is `true`.
    def write(io : IO, json : Bool = false) : Nil
      json ? write_json(io) : write_text(io)
    end

    private def write_text(io : IO) : Nil
      @artifacts.each do |artifact|
        io.puts("built #{artifact.path} (#{artifact.bytes} bytes)")
        io.puts("sha256 #{artifact.sha256}")
      end
      @install_script.try { |path| io.puts("built #{path}") }
      @install_command.try { |command| io.puts("install #{command}") }
    end

    private def write_json(io : IO) : Nil
      JSON.build(io, indent: 2) do |json|
        json.object do
          json.field("name", @name)
          json.field("version", @version)
          json.field("artifacts") do
            json.array { @artifacts.each { |artifact| write_artifact(json, artifact) } }
          end
          @install_script.try { |path| json.field("install_script", path) }
          @install_command.try { |command| json.field("install_command", command) }
        end
      end
      io.puts
    end

    private def write_artifact(json : JSON::Builder, artifact : Builder::Artifact) : Nil
      json.object do
        json.field("format", artifact.format)
        json.field("path", artifact.path)
        json.field("bytes", artifact.bytes)
        json.field("sha256", artifact.sha256)
        artifact.platform.try { |platform| json.field("platform", platform) }
      end
    end
  end
end
