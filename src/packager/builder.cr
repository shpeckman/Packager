require "file_utils"
require "random/secure"

module Packager
  # Builds deterministic archives and Linux installers from a project manifest.
  class Builder
    FORMATS           = ["tar.gz", "zip", "run"]
    REPRODUCIBLE_TIME = Time.unix(946684800)

    record Artifact, format : String, path : String, bytes : Int64, sha256 : String

    getter manifest : Manifest
    getter root : String

    def initialize(project : String, config : String? = nil, output : String = "dist", formats : Array(String)? = nil, @stdout : IO = STDOUT, @stderr : IO = STDERR)
      @root = File.realpath(project)
      raise Error.new("project is not a directory: #{project}") unless File.directory?(@root)
      config_path = config ? File.expand_path(config, @root) : ManifestFile.find(@root)
      unless File.file?(config_path)
        raise Error.new("manifest not found: #{config_path}; run `packager init #{project}`")
      end
      @manifest = parse_manifest(config_path)
      @manifest.validate!
      @formats = formats || @manifest.formats
      validate_formats!
      @output = File.expand_path(output, @root)
      if Path[@output].normalize.to_s == @root
        raise Error.new("output directory must not be the project root")
      end
    end

    # Builds every selected format and writes SHA-256 sidecar files.
    def build : Array(Artifact)
      runner = ActionRunner.new(@root, @manifest, @output, @formats, @stdout, @stderr)
      Dir.mkdir_p(@output)
      runner.run("pre-packaging", @manifest.actions.pre_packaging)

      stager = Stager.new(@root, @manifest, @output)
      stager.collect
      workspace = File.join(Dir.tempdir, "packager-#{Random::Secure.hex(12)}")
      staging = File.join(workspace, "root")
      Dir.mkdir(workspace, 0o700)
      artifacts = begin
        Dir.mkdir_p(staging)
        stager.stage(staging)
        @formats.map do |format|
          artifact = build_format(format, staging, workspace)
          write_checksum(artifact)
          artifact
        end
      ensure
        FileUtils.rm_rf(workspace)
      end
      runner.run("post-packaging", @manifest.actions.post_packaging, artifacts)
      artifacts
    end

    private def parse_manifest(path : String) : Manifest
      document = ManifestFile.read(path)
      errors = ManifestSchema.validate(document)
      unless errors.empty?
        details = errors.first(20).map { |error| "  - #{error}" }.join('\n')
        remaining = errors.size - 20
        details += "\n  - ... #{remaining} more errors" if remaining > 0
        raise Error.new("invalid manifest #{path}:\n#{details}")
      end
      Manifest.from_json(document.to_json)
    rescue ex : JSON::ParseException | YAML::ParseException
      raise Error.new("invalid manifest #{path}: #{ex.message}")
    end

    private def validate_formats! : Nil
      raise Error.new("at least one format is required") if @formats.empty?
      @formats.each do |format|
        unless FORMATS.includes?(format)
          raise Error.new("unsupported format #{format.inspect}; choose #{FORMATS.join(", ")}")
        end
      end
      if @formats.uniq.size != @formats.size
        raise Error.new("formats must not contain duplicates")
      end
    end

    private def build_format(format : String, staging : String, workspace : String) : Artifact
      basename = "#{@manifest.name}-#{@manifest.version}.#{format}"
      destination = File.join(@output, basename)
      temporary = File.join(@output, ".#{basename}.tmp-#{Random::Secure.hex(6)}")
      begin
        case format
        when "tar.gz"
          build_tar(staging, temporary)
        when "zip"
          build_zip(staging, temporary)
        when "run"
          payload = File.join(workspace, "payload.tar.gz")
          build_tar(staging, payload)
          Installer.write(temporary, payload, @manifest)
        else
          raise Error.new("unsupported format: #{format}")
        end
        File.rename(temporary, destination)
      ensure
        File.delete(temporary) if File.exists?(temporary)
      end
      Artifact.new(format, destination, File.size(destination), Checksum.file(destination))
    end

    private def build_tar(staging : String, destination : String) : Nil
      input = IO::Memory.new
      staging_entries(staging).each do |entry|
        input << "./" << entry << '\0'
      end
      input.rewind
      Command.run!("tar", [
        "--sort=name",
        "--format=gnu",
        "--mtime=@#{REPRODUCIBLE_TIME.to_unix}",
        "--owner=0",
        "--group=0",
        "--numeric-owner",
        "--no-recursion",
        "--verbatim-files-from",
        "--null",
        "--files-from=-",
        "-czf",
        destination,
      ], chdir: staging, input: input, env: Command::ARCHIVE_ENV)
    end

    private def build_zip(staging : String, destination : String) : Nil
      input = IO::Memory.new
      staging_entries(staging).each do |entry|
        entry += '/' if File.directory?(File.join(staging, entry))
        input << entry << '\n'
      end
      input.rewind
      Command.run!("zip", ["-X", "-q", destination, "-@"], chdir: staging, input: input, env: Command::ARCHIVE_ENV)
    end

    private def staging_entries(staging : String) : Array(String)
      Glob.entries(staging, "**/*").select do |path|
        File.file?(path) || File.directory?(path)
      end.map do |path|
        path[(staging.size + 1)..]
      end.sort
    end

    private def write_checksum(artifact : Artifact) : Nil
      sidecar = artifact.path + ".sha256"
      temporary = sidecar + ".tmp-#{Random::Secure.hex(6)}"
      begin
        File.write(temporary, "#{artifact.sha256}  #{File.basename(artifact.path)}\n")
        File.rename(temporary, sidecar)
      ensure
        File.delete(temporary) if File.exists?(temporary)
      end
    end
  end
end
