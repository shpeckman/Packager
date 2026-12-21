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
      if @prompt.confirm("Configure packaging actions?", default: false)
        manifest.actions.pre_packaging = prompt_actions("Pre-packaging", "shards", "build")
        manifest.actions.post_packaging = prompt_actions("Post-packaging", "scripts/sign-artifacts", "dist")
      end
      manifest
    end

    private def prompt_actions(phase : String, executable_placeholder : String, argument_placeholder : String) : Array(Array(String))
      commands = [] of Array(String)
      loop do
        executable = @prompt.ask("#{phase} executable (blank to finish)", placeholder: executable_placeholder)
        break if executable.empty?
        command = [executable]
        loop do
          argument = @prompt.ask("#{phase} argument (blank to finish)", placeholder: argument_placeholder)
          break if argument.empty?
          command << argument
        end
        commands << command
        break unless @prompt.confirm("Add another #{phase.downcase} action?", default: false)
      end
      commands
    end
  end
end
