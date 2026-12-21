require "json"
require "json-schema"

module Packager
  # Describes a package build.
  class Manifest
    include JSON::Serializable
    include JSON::Serializable::Strict

    @[JSON::Field(key: "$schema", description: "Optional JSON Schema document used by editors")]
    property schema : String? = nil
    @[JSON::Field(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$", description: "Package name used in artifact filenames")]
    property name : String
    @[JSON::Field(pattern: "^[A-Za-z0-9][A-Za-z0-9._+-]*$", description: "Package version used in artifact filenames")]
    property version : String
    property description : String = ""
    property license : String = ""
    @[JSON::Field(description: "Artifact formats to build")]
    property formats : Array(String) = ["tar.gz"]
    @[JSON::Field(description: "Project-relative source glob patterns")]
    property files : Array(String) = [] of String
    @[JSON::Field(description: "Project-relative glob patterns to omit")]
    property excludes : Array(String) = [".git", ".git/**", "dist", "dist/**"]
    @[JSON::Field(description: "Optional selected executable used as the application entrypoint")]
    property entrypoint : String? = nil
    property dependencies : Dependencies = Dependencies.new
    property installer : Installer = Installer.new
    property actions : Actions = Actions.new

    def initialize(@name : String, @version : String)
    end

    # Raises `Error` when the manifest cannot produce a safe package.
    def validate! : Nil
      unless @name.matches?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
        raise Error.new("name must start with an alphanumeric character and contain only alphanumerics, '.', '_' or '-'")
      end
      unless @version.matches?(/\A[A-Za-z0-9][A-Za-z0-9._+-]*\z/)
        raise Error.new("version must start with an alphanumeric character and contain only alphanumerics, '.', '_', '+' or '-'")
      end
      raise Error.new("files must contain at least one source pattern") if @files.empty?
      raise Error.new("formats must contain at least one format") if @formats.empty?

      @formats.each do |format|
        unless Builder::FORMATS.includes?(format)
          raise Error.new("unsupported format #{format.inspect}; choose #{Builder::FORMATS.join(", ")}")
        end
      end
      if @formats.uniq.size != @formats.size
        raise Error.new("formats must not contain duplicates")
      end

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
          raise Error.new("action executable must not be empty") if command.first.empty?
          if command.any? { |argument| argument.includes?('\0') }
            raise Error.new("action arguments must not contain null bytes")
          end
        end
      end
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

    private def validate_relative_path!(path : String, label : String) : Nil
      raise Error.new("#{label} must not be empty") if path.empty?
      raise Error.new("#{label} must be relative: #{path.inspect}") if path.starts_with?('/')
      if path.split('/').includes?("..") || path == "."
        raise Error.new("#{label} must not contain '.' or '..' path components: #{path.inspect}")
      end
      if path.split('/').any?(&.empty?) || path.split('/').includes?(".")
        raise Error.new("#{label} must be a clean relative path: #{path.inspect}")
      end
      if path.includes?('\n') || path.includes?('\r') || path.includes?('\0')
        raise Error.new("#{label} must not contain control characters")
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
end
