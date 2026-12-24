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
    getter config_path : String
    getter formats : Array(String)

    def initialize(project : String, config : String? = nil, output : String = "dist", formats : Array(String)? = nil, @stdout : IO = STDOUT, @stderr : IO = STDERR)
      @root = File.realpath(project)
      raise Error.new("project is not a directory: #{project}") unless File.directory?(@root)
      @config_path = config ? File.expand_path(config, @root) : ManifestFile.find(@root)
      unless File.file?(@config_path)
        raise Error.new("manifest not found: #{@config_path}; run `packager init #{project}`")
      end
      @manifest = ManifestFile.load(@config_path)
      @formats = formats || @manifest.formats
      validate_formats!
      @output = File.expand_path(output, @root)
      if Path[@output].normalize.to_s == @root
        raise Error.new("output directory must not be the project root")
      end
    end

    # Builds every selected format and writes SHA-256 sidecar files.
    #
    # Runs pre-packaging actions first and post-packaging actions last.
    def build : Array(Artifact)
      prepare
      artifacts = package
      finish(artifacts)
      artifacts
    end

    # Creates the output directory and runs the pre-packaging actions.
    def prepare : Nil
      Dir.mkdir_p(@output)
      runner.run("pre-packaging", @manifest.actions.pre_packaging)
    end

    # Writes every selected format and its SHA-256 sidecar to the output directory.
    #
    # Runs no actions, call `#prepare` first.
    def package : Array(Artifact)
      assemble do |pending, workspace|
        publish(pending, workspace)
        pending.map { |entry| entry[0] }
      end
    end

    # Runs the post-packaging actions for *artifacts*.
    def finish(artifacts : Array(Artifact)) : Nil
      runner.run("post-packaging", @manifest.actions.post_packaging, artifacts)
    end

    # Repeats `#prepare` and packaging, and returns the resulting artifacts without publishing them.
    #
    # Each returned path names the published artifact, while the size and hash describe the discarded rebuild.
    def rebuild : Array(Artifact)
      prepare
      assemble { |pending, _| pending.map { |entry| entry[0] } }
    end

    private def runner : ActionRunner
      ActionRunner.new(@root, @manifest, @output, @formats, @stdout, @stderr)
    end

    # The workspace stays inside the output directory so the stager excludes it and
    # earlier artifacts from every pass.
    private def assemble(& : Array(Tuple(Artifact, String)), String -> Array(Artifact)) : Array(Artifact)
      stager = Stager.new(@root, @manifest, @output)
      stager.collect
      workspace = File.join(@output, ".packager-#{Random::Secure.hex(12)}")
      staging = File.join(workspace, "root")
      Dir.mkdir(workspace, 0o700)
      begin
        Dir.mkdir_p(staging)
        stager.stage(staging)
        pending = @formats.map do |format|
          artifact, staged_path = build_format(format, staging, workspace)
          write_checksum(artifact, staged_path)
          {artifact, staged_path}
        end
        yield pending, workspace
      ensure
        FileUtils.rm_rf(workspace)
      end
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

    private def build_format(format : String, staging : String, workspace : String) : Tuple(Artifact, String)
      basename = "#{@manifest.name}-#{@manifest.version}.#{format}"
      destination = File.join(@output, basename)
      staged_path = File.join(workspace, "artifacts", basename)
      Dir.mkdir_p(File.dirname(staged_path))
      case format
      when "tar.gz"
        build_tar(staging, staged_path, staging_entries(staging))
      when "zip"
        build_zip(staging, staged_path)
      when "run"
        payload = File.join(workspace, "payload.tar.gz")
        directories, files = staging_entries(staging).partition { |entry| File.directory?(File.join(staging, entry)) }
        build_tar(staging, payload, files)
        Installer.write(staged_path, payload, @manifest, directories, files)
      else
        raise Error.new("unsupported format: #{format}")
      end
      artifact = Artifact.new(format, destination, File.size(staged_path), Checksum.file(staged_path))
      {artifact, staged_path}
    end

    private def build_tar(staging : String, destination : String, entries : Array(String)) : Nil
      input = IO::Memory.new
      entries.each do |entry|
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

    private def write_checksum(artifact : Artifact, staged_path : String) : Nil
      File.write(staged_path + ".sha256", "#{artifact.sha256}  #{File.basename(artifact.path)}\n")
    end

    private def publish(pending : Array(Tuple(Artifact, String)), workspace : String) : Nil
      backups = [] of Tuple(String, String)
      published = [] of String
      begin
        pending.each do |entry|
          destination = entry[0].path
          {destination, destination + ".sha256"}.each do |path|
            next unless File.exists?(path) || File.symlink?(path)
            backup = File.join(workspace, "backups", File.basename(path))
            Dir.mkdir_p(File.dirname(backup))
            File.rename(path, backup)
            backups << {backup, path}
          end
        end
        pending.each do |entry|
          artifact = entry[0]
          staged_path = entry[1]
          File.rename(staged_path, artifact.path)
          published << artifact.path
          File.rename(staged_path + ".sha256", artifact.path + ".sha256")
          published << artifact.path + ".sha256"
        end
      rescue ex : Exception
        published.reverse_each do |path|
          File.delete(path) if File.exists?(path) || File.symlink?(path)
        end
        backups.reverse_each { |backup, destination| File.rename(backup, destination) }
        raise ex
      end
    end
  end
end
