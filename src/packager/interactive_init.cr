module Packager
  # Builds a manifest from interactive prompt answers.
  class InteractiveInit
    DEFAULT_FILES = ["bin/**", "lib/**", "share/**", "assets/**", "README.md", "LICENSE"]

    def initialize(@prompt : Prompter)
    end

    # Returns a manifest populated through the configured prompt provider.
    def manifest(default_name : String, default_version : String) : Manifest
      name = @prompt.ask("Package name", value: default_name)
      version = @prompt.ask("Version", value: default_version)
      manifest = Manifest.new(name, version)
      manifest.description = @prompt.ask("Description")
      manifest.license = @prompt.ask("License", value: manifest.license)
      manifest.formats = @prompt.choose(
        "Artifact formats (space to select)",
        Builder::FORMATS,
        Builder::FORMATS
      )
      raise Error.new("select at least one artifact format") if manifest.formats.empty?
      entrypoint = @prompt.ask("Entrypoint (optional)", placeholder: "bin/#{name}")
      manifest.entrypoint = entrypoint.empty? ? nil : entrypoint
      manifest.files = DEFAULT_FILES.dup

      if @prompt.confirm("Bundle dependencies?", default: false)
        manifest.dependencies.bundle = true
        loop do
          source = @prompt.ask("Dependency source (blank to finish)", placeholder: "vendor/example")
          break if source.empty?
          destination = @prompt.ask("Dependency destination", value: File.join("lib", File.basename(source)))
          manifest.dependencies.files << Manifest::Mapping.new(source, destination)
          break unless @prompt.confirm("Add another dependency?", default: false)
        end
      end
      manifest.installer.prefix = @prompt.ask("Installer prefix", value: manifest.installer.prefix)
      manifest
    end
  end
end
