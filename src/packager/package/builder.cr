require "../system/cancellation"
require "../system/temporary_directory"
require "file_utils"
require "random/secure"

module Packager
  # Builds deterministic archives and Linux installers from a project manifest.
  class Builder
    FORMATS = ["tar.gz", "zip", "run"]
    # Names as printed by `uname -m`. Each runs only on machines of that name,
    # unlike `i686` or `armv7l`.
    PLATFORMS         = ["x86_64", "aarch64", "riscv64"]
    REPRODUCIBLE_TIME = Time.unix(946684800)

    # A built package; *platform* is `nil` when the manifest declares no platforms.
    record Artifact, format : String, path : String, bytes : Int64, sha256 : String, platform : String? = nil do
      # Returns the format, preceded by the platform if there is one.
      def label : String
        platform ? "#{platform} #{format}" : format
      end
    end

    getter manifest : Manifest
    getter root : String
    getter config_path : String
    getter formats : Array(String)
    getter platforms : Array(String)

    # Selects *formats* and *platforms*, or all that the manifest declares.
    #
    # Cancelling *cancellation* stops a running build, which then raises
    # `Interrupted` and publishes nothing.
    def initialize(project : String, config : String? = nil, output : String = "dist", formats : Array(String)? = nil, @stdout : IO = STDOUT, @stderr : IO = STDERR, platforms : Array(String)? = nil, @cancellation : Cancellation = Cancellation.new)
      @root = File.realpath(project)
      raise Error.new("project is not a directory: #{project}") unless File.directory?(@root)
      @config_path = config ? File.expand_path(config, @root) : ManifestFile.find(@root)
      unless File.file?(@config_path)
        raise Error.new("manifest not found: #{@config_path}; run `packager init #{project}`")
      end
      @manifest = ManifestFile.load(@config_path)
      @formats = formats || @manifest.formats
      validate_formats!
      @platforms = select_platforms(@manifest.platforms, platforms)
      @output = File.expand_path(output, @root)
      if Path[@output].normalize.to_s == @root
        raise Error.new("output directory must not be the project root")
      end
    end

    # Builds every selected format and writes SHA-256 sidecar files.
    #
    # Runs pre-packaging actions before packaging each platform and post-packaging actions last.
    def build : Array(Artifact)
      artifacts = package
      finish(artifacts)
      artifacts
    end

    # Runs the pre-packaging actions and writes every selected format and its SHA-256 sidecar to the output directory.
    #
    # Publishes nothing unless every platform and format succeeds.
    #
    # Also writes `#install_script`, and raises if that would replace a file that Packager did not generate.
    def package : Array(Artifact)
      script = install_script
      InstallScript.check_replaceable(script) if script
      assemble do |pending, workspace|
        moves = pending.flat_map do |artifact, staged_path|
          [{staged_path, artifact.path}, {staged_path + ".sha256", artifact.path + ".sha256"}]
        end
        moves << {stage_install_script(pending, workspace), script} if script
        publish(moves, workspace)
        pending.map { |entry| entry[0] }
      end
    end

    # Returns the path of the `install.sh` that `#package` writes, or `nil` if it writes none.
    #
    # It needs a manifest with a repository, and a build of the `run` format for all declared platforms.
    def install_script : String?
      return unless @manifest.repository && @formats.includes?("run")
      return unless @platforms.size == @manifest.platforms.size
      File.join(@output, InstallScript::FILENAME)
    end

    # Runs the post-packaging actions for *artifacts*.
    def finish(artifacts : Array(Artifact)) : Nil
      runner.run("post-packaging", @manifest.actions.post_packaging, artifacts)
    end

    # Repeats `#package` and returns the resulting artifacts without publishing them.
    #
    # Each returned path names the published artifact, while the size and hash describe the discarded rebuild.
    def rebuild : Array(Artifact)
      assemble { |pending, _| pending.map { |entry| entry[0] } }
    end

    private def runner : ActionRunner
      ActionRunner.new(@root, @manifest, @output, @formats, @platforms, @stdout, @stderr, @cancellation)
    end

    private def select_platforms(declared : Array(String), selected : Array(String)?) : Array(String)
      return declared unless selected
      raise Error.new("cannot select a platform: the manifest declares no platforms") if declared.empty?
      selected.each do |platform|
        unless declared.includes?(platform)
          raise Error.new("the manifest does not declare the platform #{platform.inspect}; choose #{declared.join(", ")}")
        end
      end
      raise Error.new("platforms must not contain duplicates") if selected.uniq.size != selected.size
      declared.select { |platform| selected.includes?(platform) }
    end

    # The workspace is in the output directory, so that publishing only renames
    # files. It exists only between the collection of the files and the actions
    # for the next platform: those actions may clean the output directory, and
    # a dependency mapping may select it. Until the last platform is built, the
    # finished artifacts wait outside the project.
    private def assemble(& : Array(Tuple(Artifact, String)), String -> Array(Artifact)) : Array(Artifact)
      workspace = File.join(@output, ".packager-#{Random::Secure.hex(12)}")
      artifacts = File.join(workspace, "artifacts")
      pending = [] of Tuple(Artifact, String)
      targets = @platforms.empty? ? [nil] : @platforms
      waiting = TemporaryDirectory.create("packager-build") if targets.size > 1
      begin
        targets.each_with_index do |platform, index|
          Dir.mkdir_p(@output)
          runner.run("pre-packaging", @manifest.actions.pre_packaging, platform: platform)
          unless Dir.exists?(@output)
            raise Error.new("a pre-packaging action removed the output directory #{@output}")
          end
          stager = Stager.new(@root, @manifest, @output)
          stager.collect
          Dir.mkdir(workspace, 0o700)
          directory = File.join(workspace, platform || "package")
          staging = File.join(directory, "root")
          Dir.mkdir_p(staging)
          stager.stage(staging)
          checkpoint
          check_machine(staging, platform) if platform
          @formats.each do |format|
            artifact, staged_path = build_format(format, platform, directory, workspace)
            write_checksum(artifact, staged_path)
            pending << {artifact, staged_path}
            checkpoint
          end
          next if waiting.nil? || index == targets.size - 1
          move_files(artifacts, waiting)
          FileUtils.rm_rf(workspace)
        end
        move_files(waiting, artifacts) if waiting
        checkpoint
        yield pending, workspace
      rescue ex : Exception
        # Ctrl-C also ends the archive tools, which looks like a failure of theirs.
        checkpoint
        raise ex
      ensure
        FileUtils.rm_rf(workspace)
        TemporaryDirectory.remove(waiting, @stderr) if waiting
      end
    end

    private def move_files(source : String, target : String) : Nil
      Dir.children(source).each { |name| FileUtils.mv(File.join(source, name), File.join(target, name)) }
    end

    # Raises `Interrupted` after a cancellation. The pause lets a signal that
    # arrived during a long copy take effect.
    private def checkpoint : Nil
      sleep(1.millisecond)
      @cancellation.check!
    end

    # All platforms share the working tree, so an incremental build command can
    # leave the program of the previous platform in place.
    private def check_machine(staging : String, platform : String) : Nil
      return unless entrypoint = @manifest.entrypoint
      machine = Elf.platform(File.join(staging, entrypoint))
      return if machine.nil? || machine == platform
      raise Error.new("the entrypoint #{entrypoint} was built for #{machine}, not for #{platform}; a pre-packaging action must build it for $PACKAGER_PLATFORM")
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

    private def build_format(format : String, platform : String?, directory : String, workspace : String) : Tuple(Artifact, String)
      staging = File.join(directory, "root")
      basename = {@manifest.name, @manifest.version, platform}.to_a.compact.join('-') + ".#{format}"
      destination = File.join(@output, basename)
      staged_path = File.join(workspace, "artifacts", basename)
      Dir.mkdir_p(File.dirname(staged_path))
      case format
      when "tar.gz"
        build_tar(staging, staged_path, staging_entries(staging))
      when "zip"
        build_zip(staging, staged_path)
      when "run"
        payload = File.join(directory, "payload.tar.gz")
        directories, files = staging_entries(staging).partition { |entry| File.directory?(File.join(staging, entry)) }
        build_tar(staging, payload, files)
        Installer.write(staged_path, payload, @manifest, directories, files, platform)
      else
        raise Error.new("unsupported format: #{format}")
      end
      artifact = Artifact.new(format, destination, File.size(staged_path), Checksum.file(staged_path), platform)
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
      ], chdir: staging, input: input, env: Command::ARCHIVE_ENV, cancellation: @cancellation)
    end

    private def build_zip(staging : String, destination : String) : Nil
      input = IO::Memory.new
      staging_entries(staging).each do |entry|
        entry += '/' if File.directory?(File.join(staging, entry))
        input << entry << '\n'
      end
      input.rewind
      Command.run!("zip", ["-X", "-q", destination, "-@"], chdir: staging, input: input, env: Command::ARCHIVE_ENV, cancellation: @cancellation)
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

    private def stage_install_script(pending : Array(Tuple(Artifact, String)), workspace : String) : String
      packages = pending.compact_map do |artifact, _|
        {artifact.platform, File.basename(artifact.path), artifact.sha256} if artifact.format == "run"
      end
      path = File.join(workspace, InstallScript::FILENAME)
      InstallScript.write(path, @manifest, @manifest.repository.not_nil!, packages)
      path
    end

    # Renames each staged file to its destination, or restores all destinations.
    private def publish(moves : Array(Tuple(String, String)), workspace : String) : Nil
      backups = [] of Tuple(String, String)
      published = [] of String
      begin
        moves.each do |_, path|
          next unless File.exists?(path) || File.symlink?(path)
          backup = File.join(workspace, "backups", File.basename(path))
          Dir.mkdir_p(File.dirname(backup))
          File.rename(path, backup)
          backups << {backup, path}
        end
        moves.each do |staged_path, path|
          File.rename(staged_path, path)
          published << path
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
