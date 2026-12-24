require "option_parser"

module Packager
  # Implements the packager command-line interface.
  class CLI
    HELP = <<-TEXT
    packager #{VERSION} — deterministic project archives and Linux installers

    Usage:
      packager init [PROJECT] [--name NAME] [--version VERSION] [--[no-]interactive] [--force]
      packager build [PROJECT] [--config PATH] [--output DIR] [--format FORMAT]
      packager schema [--output PATH]
      packager skill
      packager inspect ARTIFACT [--json]
      packager verify ARTIFACT [--require-checksum]

    Formats:
      tar.gz  Reproducible gzip-compressed tar archive
      zip     Reproducible ZIP archive
      run     Self-contained Linux installer with --list and --verify

    Options:
      -h, --help     Show this help
      -v, --version  Show packager version
    TEXT

    def initialize(@args : Array(String), @stdout : IO = STDOUT, @stderr : IO = STDERR)
    end

    # Runs the command and returns a process exit status.
    def run : Int32
      args = @args.dup
      command = args.shift?
      case command
      when nil, "help", "--help", "-h"
        @stdout.puts(HELP)
      when "--version", "-v", "version"
        @stdout.puts(VERSION)
      when "init"
        init(args)
      when "build"
        build(args)
      when "schema"
        schema(args)
      when "skill"
        skill(args)
      when "inspect"
        inspect(args)
      when "verify"
        verify(args)
      else
        raise Error.new("unknown command #{command.inspect}; run `packager --help`")
      end
      0
    rescue ex : Error
      @stderr.puts("packager: #{ex.message}")
      1
    rescue ex : OptionParser::InvalidOption | OptionParser::MissingOption
      @stderr.puts("packager: #{ex.message}")
      1
    rescue ex : IO::Error
      @stderr.puts("packager: #{ex.message}")
      1
    end

    private def init(args : Array(String)) : Nil
      name : String? = nil
      version = "0.1.0"
      force = false
      interactive : Bool? = nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager init [PROJECT] [--name NAME] [--version VERSION] [--[no-]interactive] [--force]"
        options.on("--name NAME", "Package name") { |value| name = value }
        options.on("--version VERSION", "Initial package version") { |value| version = value }
        options.on("-i", "--interactive", "Prompt with gum (default in a terminal)") { interactive = true }
        options.on("--no-interactive", "Write default values even in a terminal") { interactive = false }
        options.on("--force", "Replace an existing packager.json") { force = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("init accepts at most one project directory") if args.size > 1
      project = args[0]? || "."
      interactive = STDIN.tty? && STDERR.tty? if interactive.nil?
      Gum.ensure_available! if interactive
      Dir.mkdir_p(project)
      root = File.realpath(project)
      config = ManifestFile.find(root)
      if File.exists?(config) && !force
        if interactive
          unless Gum.new.confirm("Replace #{config}?", default: false)
            @stdout.puts("kept #{config}")
            return
          end
        else
          raise Error.new("manifest already exists: #{config}; use --force to replace it")
        end
      end
      package_name = name.as?(String) || default_name(root)
      manifest = if interactive
                   InteractiveInit.new(Gum.new).manifest(package_name, version)
                 else
                   Manifest.new(package_name, version).tap do |defaults|
                     defaults.formats = Builder::FORMATS.dup
                     defaults.files = InteractiveInit::DEFAULT_FILES.dup
                   end
                 end
      manifest.validate!
      ManifestFile.write(config, manifest)
      @stdout.puts("created #{config}")
      @stdout.puts("edit files and dependencies, then run `packager build #{project}`")
    end

    private def build(args : Array(String)) : Nil
      config : String? = nil
      output = "dist"
      formats = [] of String
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager build [PROJECT] [--config PATH] [--output DIR] [--format FORMAT]"
        options.on("--config PATH", "Manifest path relative to the project") { |value| config = value }
        options.on("--output DIR", "Output directory relative to the project") { |value| output = value }
        options.on("-f FORMAT", "--format FORMAT", "Build only this format; repeat or comma-separate") do |value|
          formats.concat(value.split(',').map(&.strip).reject(&.empty?))
        end
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("build accepts at most one project directory") if args.size > 1
      project = args[0]? || "."
      builder = Builder.new(project, config, output, formats.empty? ? nil : formats, stdout: @stdout, stderr: @stderr)
      builder.build.each do |artifact|
        @stdout.puts("built #{artifact.path} (#{artifact.bytes} bytes)")
        @stdout.puts("sha256 #{artifact.sha256}")
      end
    end

    private def schema(args : Array(String)) : Nil
      output : String? = nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager schema [--output PATH]"
        options.on("-o PATH", "--output PATH", "Write the schema instead of printing it") { |value| output = value }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("schema accepts no positional arguments") unless args.empty?
      content = ManifestSchema.document.to_pretty_json + '\n'
      if path = output.as?(String)
        destination = File.expand_path(path)
        Dir.mkdir_p(File.dirname(destination))
        File.write(destination, content)
        @stdout.puts("wrote #{destination}")
      else
        @stdout.print(content)
      end
    end

    private def skill(args : Array(String)) : Nil
      if args.includes?("--help") || args.includes?("-h")
        @stdout.puts("Usage: packager skill")
        return
      end
      raise Error.new("skill accepts no positional arguments") unless args.empty?
      @stdout.print(SKILL)
      @stdout.puts unless SKILL.ends_with?('\n')
    end

    private def inspect(args : Array(String)) : Nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager inspect ARTIFACT [--json]"
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      unless args.size == 1
        raise Error.new("inspect requires exactly one artifact")
      end
      inspection = Artifact.inspect(File.expand_path(args[0]))
      if json
        @stdout.puts({
          "path"    => inspection.path,
          "bytes"   => inspection.bytes,
          "sha256"  => inspection.sha256,
          "entries" => inspection.entries,
        }.to_pretty_json)
      else
        @stdout.puts("artifact: #{inspection.path}")
        @stdout.puts("bytes: #{inspection.bytes}")
        @stdout.puts("sha256: #{inspection.sha256}")
        @stdout.puts("files:")
        inspection.entries.each { |entry| @stdout.puts("  #{entry}") }
      end
    end

    private def verify(args : Array(String)) : Nil
      require_checksum = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager verify ARTIFACT [--require-checksum]"
        options.on("--require-checksum", "Fail when the SHA-256 sidecar is absent") { require_checksum = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      unless args.size == 1
        raise Error.new("verify requires exactly one artifact")
      end
      path = File.expand_path(args[0])
      sidecar_verified = Artifact.verify(path)
      if require_checksum && !sidecar_verified
        raise Error.new("checksum sidecar not found: #{path}.sha256")
      end
      @stdout.puts("valid: #{path}")
      @stdout.puts("sha256: #{Checksum.file(path)}")
      @stdout.puts(sidecar_verified ? "checksum sidecar: verified" : "checksum sidecar: not present")
    end

    private def default_name(root : String) : String
      basename = File.basename(root)
      normalized = basename.gsub(/[^A-Za-z0-9._-]+/, "-").gsub(/\A[^A-Za-z0-9]+/, "")
      normalized.empty? ? "project" : normalized
    end
  end
end
