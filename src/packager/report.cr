require "json"

module Packager
  # Renders the artifacts of one build as text or JSON.
  struct Report
    getter name : String
    getter version : String
    getter artifacts : Array(Builder::Artifact)

    def initialize(manifest : Manifest, @artifacts : Array(Builder::Artifact))
      @name = manifest.name
      @version = manifest.version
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
    end

    private def write_json(io : IO) : Nil
      io.puts({
        "name"      => @name,
        "version"   => @version,
        "artifacts" => @artifacts.map do |artifact|
          fields = {
            "format" => artifact.format,
            "path"   => artifact.path,
            "bytes"  => artifact.bytes,
            "sha256" => artifact.sha256,
          }
          artifact.platform.try { |platform| fields["platform"] = platform }
          fields
        end,
      }.to_pretty_json)
    end
  end
end
