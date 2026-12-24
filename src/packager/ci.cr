module Packager
  # Builds a project and runs post-packaging actions only after every check passes.
  class CI
    def initialize(@builder : Builder, @tag : String? = nil, @reproducible : Bool = false, @log : IO = STDOUT)
    end

    # Returns the verified artifacts.
    #
    # Raises `Error` on the first failed check. Artifacts written before the failure stay in the output directory.
    def run : Array(Builder::Artifact)
      check_tag
      @builder.prepare
      artifacts = @builder.package
      verify(artifacts)
      check_reproducible(artifacts) if @reproducible
      @builder.finish(artifacts)
      artifacts
    end

    private def check_tag : Nil
      return unless tag = @tag
      version = @builder.manifest.version
      unless tag == version || tag == "v#{version}"
        raise Error.new("tag #{tag.inspect} does not match manifest version #{version.inspect}")
      end
      @log.puts("tag #{tag} matches version #{version}")
    end

    private def verify(artifacts : Array(Builder::Artifact)) : Nil
      artifacts.each do |artifact|
        Artifact.verify(artifact.path, require_checksum: true)
        @log.puts("verified #{artifact.path}")
      end
    end

    # Hashes the published files again because the repeated pre-packaging actions may have changed them.
    private def check_reproducible(artifacts : Array(Builder::Artifact)) : Nil
      rebuilt = @builder.rebuild
      differences = artifacts.zip(rebuilt).compact_map do |artifact, repeat|
        published = File.file?(artifact.path) ? Checksum.file(artifact.path) : "missing"
        next if published == artifact.sha256 && repeat.sha256 == artifact.sha256
        if published == artifact.sha256
          "  - #{artifact.format}: first #{artifact.sha256}, second #{repeat.sha256}"
        else
          "  - #{artifact.format}: published artifact changed during the rebuild: expected #{artifact.sha256}, got #{published}"
        end
      end
      unless differences.empty?
        raise Error.new("build is not reproducible:\n#{differences.join('\n')}")
      end
      @log.puts("reproducible: #{artifacts.size} artifacts match a second build")
    end
  end
end
