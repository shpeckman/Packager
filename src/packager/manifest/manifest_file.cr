require "json"
require "random/secure"
require "yaml"

module Packager
  # Locates, parses, and writes JSON or YAML package manifests.
  module ManifestFile
    DEFAULT_FILENAMES = ["packager.json", "packager.yml"]

    # Returns the default manifest path and raises `Error` when both formats exist.
    def self.find(root : String) : String
      existing = DEFAULT_FILENAMES.map { |name| File.join(root, name) }.select { |path| File.file?(path) }
      case existing.size
      when 0
        File.join(root, DEFAULT_FILENAMES.first)
      when 1
        existing.first
      else
        raise Error.new("multiple manifests found: #{existing.join(", ")}; use --config to choose one")
      end
    end

    # Parses *path* into JSON-compatible data for schema validation.
    def self.read(path : String) : JSON::Any
      if yaml?(path)
        JSON.parse(YAML.parse(File.read(path)).to_json)
      else
        JSON.parse(File.read(path))
      end
    end

    # Returns the validated manifest stored at *path*.
    #
    # Raises `Error` when the file cannot be parsed or breaks a manifest rule.
    def self.load(path : String) : Manifest
      document = read(path)
      reject!(ManifestSchema.validate(document), "manifest", path)
      manifest = Manifest.from_json(document.to_json)
      manifest.validate!
      manifest
    rescue ex : JSON::ParseException | YAML::ParseException
      raise Error.new("invalid manifest #{path}: #{ex.message}")
    end

    # Raises `Error` listing *errors* found in the *kind* of file at *path*, if there are any.
    def self.reject!(errors : Array(JSON::Schema::Error), kind : String, path : String) : Nil
      return if errors.empty?
      details = errors.first(20).map { |error| "  - #{error}" }.join('\n')
      remaining = errors.size - 20
      details += "\n  - ... #{remaining} more errors" if remaining > 0
      raise Error.new("invalid #{kind} #{path}:\n#{details}")
    end

    # Atomically writes *manifest* in the format indicated by *path*.
    def self.write(path : String, manifest : Manifest) : Nil
      content = if yaml?(path)
                  YAML.parse(manifest.to_json).to_yaml
                else
                  manifest.to_pretty_json + '\n'
                end
      temporary = File.join(File.dirname(path), ".#{File.basename(path)}.tmp-#{Random::Secure.hex(12)}")
      mode = File.info(path).permissions.value if File.file?(path) && !File.symlink?(path)
      begin
        File.write(temporary, content)
        File.chmod(temporary, mode) if mode
        File.rename(temporary, path)
      ensure
        File.delete(temporary) if File.exists?(temporary)
      end
    end

    private def self.yaml?(path : String) : Bool
      extension = File.extname(path).downcase
      extension == ".yml" || extension == ".yaml"
    end
  end
end
