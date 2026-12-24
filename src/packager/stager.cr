require "file_utils"
require "set"

module Packager
  # Selects project files and copies them into a deterministic package root.
  class Stager
    getter files = {} of String => String
    getter directories = Set(String).new

    def initialize(@root : String, @manifest : Manifest, @output : String)
    end

    # Returns source and destination paths for all package files.
    def collect : Hash(String, String)
      @root = File.realpath(@root)
      @manifest.files.each do |pattern|
        Glob.entries(@root, pattern).sort.each do |path|
          add_project_path(path)
        end
      end
      if @manifest.dependencies.bundle
        @manifest.dependencies.files.each { |mapping| add_mapping(mapping) }
      end
      if @files.empty? && @directories.empty?
        raise Error.new("no files or directories selected; adjust files or dependency mappings in packager.json")
      end
      validate_destinations!
      validate_entrypoint!
      @files
    end

    # Copies selected files into *staging* with stable modes and timestamps.
    def stage(staging : String) : Nil
      Dir.mkdir_p(staging)
      @directories.to_a.sort.each do |destination|
        Dir.mkdir_p(File.join(staging, destination))
      end
      @files.keys.sort.each do |destination|
        source = safe_source(@files[destination])
        target = File.join(staging, destination)
        Dir.mkdir_p(File.dirname(target))
        File.open(source, "r") do |input|
          File.open(target, "w") do |output|
            IO.copy(input, output)
          end
        end
        executable = (File.info(source).permissions.value & 0o111) != 0
        File.chmod(target, executable ? 0o755 : 0o644)
        File.touch(target, Builder::REPRODUCIBLE_TIME)
      end

      directories = Glob.entries(staging, "**/*").select do |path|
        File.directory?(path)
      end
      directories.sort_by! { |path| -path.size }
      directories.each do |path|
        File.chmod(path, 0o755)
        File.touch(path, Builder::REPRODUCIBLE_TIME)
      end
      File.chmod(staging, 0o755)
      File.touch(staging, Builder::REPRODUCIBLE_TIME)
    end

    private def add_project_path(path : String) : Nil
      relative = relative_path(path)
      return if excluded?(relative)
      add_path(path, relative, apply_excludes: true)
    end

    private def add_mapping(mapping : Manifest::Mapping) : Nil
      source = File.expand_path(mapping.source, @root)
      ensure_inside_root!(source)
      unless File.exists?(source) || File.symlink?(source)
        raise Error.new("dependency source does not exist: #{mapping.source}")
      end
      add_path(source, mapping.destination, apply_excludes: false)
    end

    private def add_path(path : String, destination : String, apply_excludes : Bool) : Nil
      path = safe_source(path)
      validate_destination!(destination)
      info = File.info(path, follow_symlinks: false)
      if info.directory?
        if @files.has_key?(destination)
          raise Error.new("file and directory sources collide at package path #{destination.inspect}")
        end
        @directories << destination unless destination == "."
        Dir.children(path).sort.each do |child|
          child_path = File.join(path, child)
          child_destination = destination == "." ? child : File.join(destination, child)
          next if apply_excludes && excluded?(relative_path(child_path))
          add_path(child_path, child_destination, apply_excludes)
        end
      elsif info.file?
        if @directories.includes?(destination)
          raise Error.new("file and directory sources collide at package path #{destination.inspect}")
        end
        if previous = @files[destination]?
          if previous != path
            raise Error.new("multiple sources map to package path #{destination.inspect}")
          end
        else
          @files[destination] = path
        end
      else
        raise Error.new("only regular files and directories can be packaged: #{display_path(path)}")
      end
    end

    private def safe_source(path : String) : String
      normalized = Path[path].normalize.to_s
      relative = relative_path(normalized)
      current = @root
      relative.split('/').each do |component|
        next if component == "."
        current = File.join(current, component)
        if File.info(current, follow_symlinks: false).symlink?
          raise Error.new("symbolic links are not supported: #{display_path(current)}")
        end
      end
      canonical = File.realpath(normalized)
      ensure_inside_root!(canonical)
      canonical
    end

    private def validate_destination!(destination : String) : Nil
      if destination.includes?('\n') || destination.includes?('\r') || destination.includes?('\0')
        raise Error.new("package paths must not contain control characters: #{destination.inspect}")
      end
    end

    private def excluded?(relative : String) : Bool
      return true if output_excluded?(relative)
      components = relative.split('/')
      candidates = (1..components.size).map { |size| components[0, size].join('/') }
      @manifest.excludes.any? do |pattern|
        candidates.any? { |candidate| File.match?(pattern, candidate) }
      end
    end

    private def output_excluded?(relative : String) : Bool
      output = Path[@output].normalize.to_s
      return false unless output.starts_with?(@root.ends_with?('/') ? @root : @root + '/')
      output_relative = relative_path(output)
      relative == output_relative || relative.starts_with?(output_relative + '/')
    end

    private def ensure_inside_root!(path : String) : Nil
      normalized = Path[path].normalize.to_s
      return if normalized == @root || normalized.starts_with?(@root + '/')
      raise Error.new("selected source must stay inside the project: #{path}")
    end

    private def relative_path(path : String) : String
      normalized = Path[path].normalize.to_s
      return "." if normalized == @root
      prefix = @root.ends_with?('/') ? @root : @root + '/'
      unless normalized.starts_with?(prefix)
        raise Error.new("selected path escapes the project: #{path}")
      end
      normalized[prefix.size..]
    end

    private def display_path(path : String) : String
      normalized = Path[path].normalize.to_s
      normalized.starts_with?(@root + '/') || normalized == @root ? relative_path(normalized) : path
    end

    private def validate_destinations! : Nil
      @files.each_key do |destination|
        components = destination.split('/')
        (1...components.size).each do |size|
          ancestor = components[0, size].join('/')
          if @files.has_key?(ancestor)
            raise Error.new("file package path #{ancestor.inspect} conflicts with nested path #{destination.inspect}")
          end
        end
      end
    end

    private def validate_entrypoint! : Nil
      if entrypoint = @manifest.entrypoint
        source = @files[entrypoint]? || raise Error.new("entrypoint is not selected for packaging: #{entrypoint}")
        unless (File.info(source).permissions.value & 0o111) != 0
          raise Error.new("entrypoint must be executable: #{entrypoint}")
        end
      end
    end
  end
end
