module Packager
  # Completes a release whose packages were built separately, such as one
  # platform per machine, without building them again.
  class Merge
    CHECKSUMS = "SHA256SUMS"

    getter manifest : Manifest

    # Raises `Error` when no manifest is found in *project*.
    def initialize(project : String, config : String? = nil)
      root = File.realpath(project)
      path = config ? File.expand_path(config, root) : ManifestFile.find(root)
      raise Error.new("manifest not found: #{path}; run `packager init #{project}`") unless File.file?(path)
      @manifest = ManifestFile.load(path)
    end

    # Verifies *artifacts*, writes the combined checksums and, for a manifest
    # with a repository, `install.sh` beside them, and returns the written paths.
    #
    # Raises `Error` when an artifact is damaged, has no checksum file or does
    # not belong to the manifest, or when a platform's installer is missing.
    def run(artifacts : Array(String)) : Array(String)
      paths = artifacts.map { |path| File.expand_path(path) }.uniq!.sort!
      raise Error.new("merge requires at least one artifact") if paths.empty?
      directory = File.dirname(paths.first)
      unless paths.all? { |path| File.dirname(path) == directory }
        raise Error.new("merge requires all artifacts in one directory")
      end

      platforms = expected_names
      paths.each do |path|
        name = File.basename(path)
        next if platforms.has_key?(name)
        raise Error.new("#{name} is not a package of #{@manifest.name} #{@manifest.version}")
      end
      paths.each { |path| Artifact.verify(path, require_checksum: true) }
      checksums = paths.to_h { |path| {File.basename(path), Checksum.file(path)} }
      write(directory, checksums, installers(checksums))
    end

    private def platforms : Array(String?)
      @manifest.platforms.empty? ? [nil] of String? : @manifest.platforms.map(&.as(String?))
    end

    private def expected_names : Hash(String, String?)
      names = {} of String => String?
      platforms.each do |platform|
        Builder::FORMATS.each { |format| names[@manifest.package_name(format, platform)] = platform }
      end
      names
    end

    private def installers(checksums : Hash(String, String)) : Array(Tuple(String?, String, String))?
      return unless @manifest.repository && @manifest.formats.includes?("run")
      platforms.map do |platform|
        name = @manifest.package_name("run", platform)
        checksum = checksums[name]? || raise Error.new("#{InstallScript::FILENAME} requires #{name}")
        {platform, name, checksum}
      end
    end

    private def write(directory : String, checksums : Hash(String, String),
                      installers : Array(Tuple(String?, String, String))?) : Array(String)
      script = File.join(directory, InstallScript::FILENAME)
      InstallScript.check_replaceable(script) if installers

      # Inside the output directory, so that publishing only renames.
      workspace = File.join(directory, ".packager-#{Random::Secure.hex(12)}")
      Dir.mkdir(workspace, 0o700)
      begin
        staged = File.join(workspace, CHECKSUMS)
        File.write(staged, checksums.join { |name, checksum| "#{checksum}  #{name}\n" })
        moves = [{staged, File.join(directory, CHECKSUMS)}]
        if installers
          staged = File.join(workspace, InstallScript::FILENAME)
          InstallScript.write(staged, @manifest, @manifest.repository.not_nil!, installers)
          moves << {staged, script}
        end
        Publication.publish(moves, workspace)
        moves.map(&.last)
      ensure
        FileUtils.rm_rf(workspace)
      end
    end
  end
end
