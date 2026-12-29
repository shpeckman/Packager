require "json"
require "json-schema"
require "../package/release_host"

# Describes a package build.
class Packager::Manifest
  include JSON::Serializable
  include JSON::Serializable::Strict
  include ManifestRules

  @[JSON::Field(key: "$schema", description: "Optional JSON Schema document used by editors")]
  property schema : String? = nil
  @[JSON::Field(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$", description: "Package name used in artifact filenames")]
  property name : String
  @[JSON::Field(pattern: "^[A-Za-z0-9][A-Za-z0-9._+-]*$", description: "Package version used in artifact filenames")]
  property version : String
  property description : String = ""
  property license : String = ""
  @[JSON::Field(ignore_serialize: repository.nil?, pattern: ::Packager::ReleaseHost::PATTERN, description: "Repository, as OWNER/NAME on GitHub or as a github.com, gitlab.com or tangled.org URL, whose releases the generated install.sh downloads from")]
  property repository : String? = nil
  @[JSON::Field(description: "Artifact formats to build")]
  property formats : Array(String) = ["tar.gz"]
  @[JSON::Field(ignore_serialize: platforms.empty?, description: "Machine architectures to build separate packages for, as printed by uname -m")]
  property platforms : Array(String) = [] of String
  @[JSON::Field(description: "Project-relative source glob patterns")]
  property files : Array(String) = [] of String
  @[JSON::Field(description: "Project-relative glob patterns to omit")]
  property excludes : Array(String) = [".git", ".git/**", "dist", "dist/**"]
  @[JSON::Field(description: "Optional selected executable used as the application entrypoint")]
  property entrypoint : String? = nil
  property dependencies : Dependencies = Dependencies.new
  property installer : Installer = Installer.new
  property actions : Actions = Actions.new
  @[JSON::Field(ignore_serialize: package.default?, description: "What packager package and the packaging actions need")]
  property package : Package = Package.new
  @[JSON::Field(ignore_serialize: workflows.empty?, description: "Named command sequences started with packager run")]
  property workflows : Hash(String, Workflow) = {} of String => Workflow

  @[JSON::Field(ignore_serialize: pushes.empty?, description: "Workflows that the hook of packager hook install starts for the pushed refs")]
  property pushes : Array(PushRule) = [] of PushRule

  @[JSON::Field(ignore_serialize: needs.empty?, description: "Names of the workspace members that this one needs")]
  property needs : Array(String) = [] of String
  @[JSON::Field(ignore_serialize: workspace.nil?, description: "Packages of a monorepo; only read in the manifest at the top of the repository")]
  property workspace : Workspace? = nil

  def initialize(@name : String, @version : String)
  end

  # Raises `Error` when the manifest cannot produce a safe package.
  # Returns the file name of the package in *format* for *platform*.
  def package_name(format : String, platform : String? = nil) : String
    {@name, @version, platform}.to_a.compact.join('-') + ".#{format}"
  end

  def validate! : Nil
    unless @name.matches?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
      raise Error.new("name must start with an alphanumeric character and contain only alphanumerics, '.', '_' or '-'")
    end
    unless @version.matches?(/\A[A-Za-z0-9][A-Za-z0-9._+-]*\z/)
      raise Error.new("version must start with an alphanumeric character and contain only alphanumerics, '.', '_', '+' or '-'")
    end
    raise Error.new("files must contain at least one source pattern") if @files.empty?
    raise Error.new("formats must contain at least one format") if @formats.empty?
    if repository = @repository
      ReleaseHost.parse(repository)
      unless @formats.includes?("run")
        raise Error.new("repository needs the run format, which install.sh downloads")
      end
    end

    @formats.each do |format|
      unless Builder::FORMATS.includes?(format)
        raise Error.new("unsupported format #{format.inspect}; choose #{Builder::FORMATS.join(", ")}")
      end
    end
    if @formats.uniq.size != @formats.size
      raise Error.new("formats must not contain duplicates")
    end
    @platforms.each do |platform|
      unless Builder::PLATFORMS.includes?(platform)
        raise Error.new("unsupported platform #{platform.inspect}; choose #{Builder::PLATFORMS.join(", ")}")
      end
    end
    raise Error.new("platforms must not contain duplicates") if @platforms.uniq.size != @platforms.size

    @files.each { |pattern| validate_source_pattern!(pattern) }
    @excludes.each { |pattern| validate_source_pattern!(pattern) }
    @entrypoint.try { |path| validate_relative_path!(path, "entrypoint") }
    validate_relative_path!(@installer.prefix.lchop('/'), "installer.prefix") unless @installer.prefix == "/"
    unless @installer.prefix.starts_with?('/')
      raise Error.new("installer.prefix must be an absolute path")
    end
    if @installer.prefix.includes?('\n') || @installer.prefix.includes?('\r') || @installer.prefix.includes?('\0')
      raise Error.new("installer.prefix must not contain control characters")
    end

    @dependencies.files.each do |mapping|
      validate_relative_path!(mapping.source, "dependency source")
      validate_relative_path!(mapping.destination, "dependency destination")
    end
    {@actions.pre_packaging, @actions.post_packaging}.each do |commands|
      commands.each do |command|
        raise Error.new("actions must not contain empty commands") if command.empty?
        validate_executable!(command, "action")
      end
    end
    @package.validate!
    @workflows.each { |name, workflow| workflow.validate!(name) }
    @workflows.each_key { |name| Workflow.order(@workflows, name) }
    @pushes.each_with_index(1) { |rule, number| rule.validate!("push rule #{number}", @workflows.keys) }
    raise Error.new("needs must not contain duplicates") if @needs.uniq.size != @needs.size
    @workspace.try(&.validate!)
  end

  private def validate_source_pattern!(pattern : String) : Nil
    raise Error.new("source patterns must not be empty") if pattern.empty?
    raise Error.new("source pattern must be relative: #{pattern.inspect}") if pattern.starts_with?('/')
    if pattern.split('/').includes?("..")
      raise Error.new("source pattern must not contain '..': #{pattern.inspect}")
    end
    if pattern.includes?('\n') || pattern.includes?('\r') || pattern.includes?('\0')
      raise Error.new("source pattern must not contain control characters: #{pattern.inspect}")
    end
  end

  # Configures optional dependency files copied into the package.
  class Dependencies
    include JSON::Serializable
    include JSON::Serializable::Strict

    property bundle : Bool = false
    property files : Array(Mapping) = [] of Mapping

    def initialize
    end
  end

  # Lists the packages of a monorepo, which `Packager::Workspace` reads.
  class Workspace
    include JSON::Serializable
    include JSON::Serializable::Strict
    include ManifestRules

    @[JSON::Field(description: "Directories of the members, relative to the top of the repository; may contain glob patterns")]
    property members : Array(String)

    def initialize(@members : Array(String))
    end

    # Raises `Error` for a missing or invalid member.
    def validate! : Nil
      raise Error.new("workspace needs at least one member") if @members.empty?
      @members.each { |pattern| validate_relative_path!(pattern, "workspace member") }
    end
  end

  # Maps a project-local dependency file or directory to an archive path.
  class Mapping
    include JSON::Serializable
    include JSON::Serializable::Strict

    @[JSON::Field(min_length: 1, description: "Project-local dependency file or directory")]
    property source : String
    @[JSON::Field(min_length: 1, description: "Clean relative package destination")]
    property destination : String

    def initialize(@source : String, @destination : String)
    end
  end

  # Configures commands executed around the packaging lifecycle.
  class Actions
    include JSON::Serializable
    include JSON::Serializable::Strict

    @[JSON::Field(key: "pre-packaging", description: "Argument-array commands run before file collection")]
    property pre_packaging : Array(Array(String)) = [] of Array(String)
    @[JSON::Field(key: "post-packaging", description: "Argument-array commands run after artifacts and checksums")]
    property post_packaging : Array(Array(String)) = [] of Array(String)

    def initialize
    end
  end

  # Describes the release of a package and the secrets for it.
  class Package
    include JSON::Serializable
    include JSON::Serializable::Strict

    @[JSON::Field(description: "Whether packager package also publishes a release")]
    property release : Bool = false
    @[JSON::Field(description: "Environment variables that the packaging actions and packager package need; never put values here")]
    property secrets : Array(String) = [] of String

    def initialize
    end

    # Returns whether nothing is set.
    def default? : Bool
      !@release && @secrets.empty?
    end

    # Raises `Error` for a name that cannot be a secret.
    def validate! : Nil
      @secrets.each { |name| Workflow.validate_variable!(name, "", "package secrets") }
      raise Error.new("package secrets must be unique") unless @secrets.uniq.size == @secrets.size
    end
  end

  # Configures self-contained Linux installers.
  class Installer
    include JSON::Serializable
    include JSON::Serializable::Strict

    @[JSON::Field(pattern: "^/", description: "Absolute default installation prefix")]
    property prefix : String = "/usr/local"

    def initialize
    end
  end
end
