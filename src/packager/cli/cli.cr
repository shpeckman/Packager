require "option_parser"

module Packager
  # Implements the packager command-line interface.
  class CLI
    HELP = <<-TEXT
    packager #{VERSION} — deterministic project archives and Linux installers

    Usage:
      packager init [PROJECT] [--name NAME] [--version VERSION] [--[no-]interactive] [--force]
      packager check [PROJECT] [--config PATH] [--json]
      packager build [PROJECT] [--config PATH] [--output DIR] [--format FORMAT] [--platform PLATFORM] [--json]
      packager ci [PROJECT] [--tag TAG] [--reproducible] [BUILD OPTIONS]
      packager run NAME [PROJECT] [--input NAME=VALUE]... [--config PATH] [--dry-run] [--clean] [--revision REV] [--jobs N] [--container IMAGE | --no-container] [--[no-]status] [--no-user-config]
      packager run --list [PROJECT] [--config PATH] [--json]
      packager hook install NAME [PROJECT] [--input NAME=VALUE]... [--config PATH] [--jobs N] [--container IMAGE | --no-container] [--[no-]status]
      packager hook install --rules [PROJECT] [--input NAME=VALUE]... [--config PATH] [--jobs N] [--container IMAGE | --no-container] [--[no-]status]
      packager hook install --pre-commit [PROJECT]
      packager hook uninstall [--pre-commit] [PROJECT]
      packager hook show [PROJECT] [--pre-commit] [--json]
      packager timer install NAME [PROJECT] --schedule WHEN [--input NAME=VALUE]... [--config PATH] [--clean] [--revision REV] [--jobs N] [--container IMAGE | --no-container] [--[no-]status] [--no-user-config]
      packager timer uninstall NAME [PROJECT]
      packager timer list [--json]
      packager runner install NAME [PROJECT] [--input NAME=VALUE]... [--branch BRANCH]... [--remote REMOTE] [--interval SECONDS] [--config PATH] [--jobs N] [--container IMAGE | --no-container] [--[no-]status]
      packager runner uninstall NAME [PROJECT]
      packager runner list [--json]
      packager package [PROJECT] [--level LEVEL] [--[no-]release] [--local] [--config PATH] [--dry-run]
      packager secret set NAME [PROJECT]
      packager secret unset NAME [PROJECT]
      packager secret list [PROJECT] [--json]
      packager secret exec NAME... [--project PATH] -- COMMAND...
      packager schema [--output PATH]
      packager config [--json | --schema]
      packager skill
      packager inspect ARTIFACT [--json]
      packager verify ARTIFACT... [--require-checksum]
      packager merge ARTIFACT... [--project PATH] [--config PATH] [--json]

    Formats:
      tar.gz  Reproducible gzip-compressed tar archive
      zip     Reproducible ZIP archive
      run     Self-contained Linux installer with --list and --verify

    Options:
      -h, --help     Show this help
      -v, --version  Show packager version
    TEXT

    # The size in bytes above which the log of the push hook starts over.
    private REPORT_LOG_LIMIT = 65536

    # Options shared by the commands that build artifacts.
    private class BuildSettings
      getter? json = false
      getter? help = false
      @config : String? = nil
      @output = "dist"
      @formats = [] of String
      @platforms = [] of String

      def register(options : OptionParser) : Nil
        options.on("--config PATH", "Manifest path relative to the project") { |value| @config = value }
        options.on("--output DIR", "Output directory relative to the project") { |value| @output = value }
        options.on("-f FORMAT", "--format FORMAT", "Build only this format; repeat or comma-separate") do |value|
          @formats.concat(split(value))
        end
        options.on("--platform PLATFORM", "Build only for this platform of the manifest; repeat or comma-separate") do |value|
          platforms = split(value)
          # An unset variable in a script must not select every platform.
          raise Error.new("--platform requires the name of a platform") if platforms.empty?
          @platforms.concat(platforms)
        end
        options.on("--json", "Write machine-readable JSON to stdout and logs to stderr") { @json = true }
        options.on("-h", "--help", "Show this help") { @help = true }
      end

      def builder(project : String, stdout : IO, stderr : IO, cancellation : Cancellation) : Builder
        Builder.new(project, @config, @output, @formats.empty? ? nil : @formats, stdout: stdout, stderr: stderr, platforms: @platforms.empty? ? nil : @platforms, cancellation: cancellation)
      end

      private def split(value : String) : Array(String)
        value.split(',').map(&.strip).reject(&.empty?)
      end
    end

    # A project ready to run, as the options ask for.
    #
    # Without a checkout *commit*, *cache* and *container* are `nil`.
    private record Workspace,
      builder : Builder,
      secrets : SecretStore,
      environment : Hash(String, String?) = {} of String => String?,
      commit : String? = nil,
      cache : CacheStore? = nil,
      container : Container? = nil do
      # Returns a runner whose *packager* and *parallel* mean the same as for `WorkflowRunner.new`.
      def runner(stdout : IO, stderr : IO, reporter : Reporter?, packager : String, cancellation : Cancellation, parallel : Int32, inputs : Hash(String, String)) : WorkflowRunner
        WorkflowRunner.new(
          builder.root, builder.manifest, stdout, stderr, reporter, packager,
          environment: environment, cancellation: cancellation, parallel: parallel, cache: cache, container: container, inputs: inputs, secrets: secrets
        )
      end
    end

    # Options of the commands that run a workflow.
    private class RunSettings
      getter? list = false
      getter? json = false
      getter? dry_run = false
      getter? help = false

      def status? : Bool
        @status || false
      end

      @status : Bool? = nil

      def jobs : Int32
        @jobs || 1
      end

      @jobs : Int32? = nil
      # The values given with `--input`.
      getter inputs = {} of String => String
      # The commit to run in a temporary checkout, or `nil` for the project as it is.
      property revision : String? = nil

      # The pushed ref that steps get as `PACKAGER_REF`.
      property ref : String? = nil
      @config : String? = nil
      # The image for the containers of the steps, or `nil` to run them directly.
      @image : String? = nil
      @image_given = false
      @ignore_config = false

      # Registers the options of the run command.
      def register(options : OptionParser) : Nil
        options.on("--list", "List the workflows in the manifest") { @list = true }
        options.on("--json", "With --list, write machine-readable JSON") { @json = true }
        options.on("--dry-run", "Show the steps without running them") { @dry_run = true }
        register_unattended(options)
      end

      # Registers the options that a timer accepts too.
      def register_unattended(options : OptionParser) : Nil
        options.on("--clean", "Run in a temporary checkout of the last commit") { @revision ||= "HEAD" }
        options.on("--revision REV", "Run in a temporary checkout of REV; implies --clean") { |value| @revision = value }
        options.on("--no-user-config", "Ignore the user configuration") { @ignore_config = true }
        register_common(options)
      end

      # Registers the options that a push hook accepts too.
      def register_common(options : OptionParser) : Nil
        options.on("--status", "Set the commit status on GitHub (gh) or GitLab (glab)") { @status = true }
        options.on("--no-status", "Set no commit status, whatever the user configuration says") { @status = false }
        options.on("--no-container", "Run on the host, whatever the user configuration says") do
          @image = nil
          @image_given = true
        end
        options.on("-j N", "--jobs N", "Run up to N jobs at once (default: 1)") do |value|
          @jobs = value.to_i? || 0
          raise Error.new("--jobs must be a whole number of at least 1: #{value.inspect}") if jobs < 1
        end
        options.on("--input NAME=VALUE", "Set an input of the workflow; may be repeated") do |value|
          name, separator, given = value.partition('=')
          raise Error.new("--input must have the form NAME=VALUE: #{value.inspect}") if name.empty? || separator.empty?
          raise Error.new("--input #{name} is given twice") if @inputs.has_key?(name)
          @inputs[name] = given
        end
        options.on("--container IMAGE", "Run every step in a podman container of IMAGE") do |value|
          # podman would read it as an option.
          raise Error.new("--container must name an image: #{value.inspect}") if value.blank? || value.starts_with?('-')
          @image = value
          @image_given = true
        end
        options.on("--config PATH", "Manifest path relative to the project") { |value| @config = value }
        options.on("-h", "--help", "Show this help") { @help = true }
      end

      # Fills the options that were not given from the user configuration. The
      # container and the commit status apply only to a *checkout*; the block
      # returns the repository that would receive the status.
      def apply_user_config(checkout : Bool, & : -> Repository?) : Nil
        return if @ignore_config
        config = Config.load
        merge(config)
        return unless checkout
        @image = config.run.container unless @image_given
        @status = true if @status.nil? && config.run.status && yield
      end

      protected def merge(config : Config) : Nil
        @jobs ||= config.run.jobs
      end

      # Raises `Error` when `--container` would give the steps the project itself.
      def check_container! : Nil
        return if @image.nil? || @revision
        raise Error.new("--container requires --clean or --revision, so that the steps change only a checkout")
      end

      # Pulls the image for `--container` unless it is there already.
      def pull_image(stderr : IO, cancellation : Cancellation) : Nil
        @image.try { |image| Container.pull(image, stderr, cancellation) }
      end

      # Returns the manifest path relative to *project*, so that it names the
      # same file in every checkout.
      #
      # Raises `Error` when the manifest is outside the repository.
      def committed_config(project : String) : String?
        return unless config = @config
        top, prefix = Git.locate(project)
        root = prefix.empty? ? top : File.join(top, prefix)
        path = File.expand_path(config, root)
        # The repository path has no symbolic links, so the manifest path must not have any either.
        path = File.join(File.realpath(File.dirname(path)), File.basename(path)) if Dir.exists?(File.dirname(path))
        unless path.starts_with?("#{top.rchop('/')}/")
          raise Error.new("--config #{config} is outside the repository, so no commit contains it")
        end
        Path[path].relative_to(root).to_s
      end

      # Returns the arguments that `#register_common` parses back to the same
      # options for any checkout of *project*.
      def common_arguments(project : String) : Array(String)
        arguments = [] of String
        committed_config(project).try { |path| arguments << "--config" << path }
        arguments << "--jobs" << jobs.to_s if jobs > 1
        @image.try { |image| arguments << "--container" << image }
        arguments << "--status" if status?
        arguments.concat(input_arguments)
      end

      # Returns the arguments that `#register_unattended` parses back to the
      # same options for *project* from any working directory.
      def unattended_arguments(project : String) : Array(String)
        if revision = @revision
          return ["--no-user-config", "--revision", revision] + common_arguments(project)
        end
        arguments = ["--no-user-config"]
        # Without a checkout the manifest may be outside the repository, or there may be none.
        @config.try { |path| arguments << "--config" << File.expand_path(path, File.realpath(project)) }
        arguments << "--jobs" << jobs.to_s if jobs > 1
        arguments.concat(input_arguments)
      end

      private def input_arguments : Array(String)
        @inputs.flat_map { |name, value| ["--input", "#{name}=#{value}"] }
      end

      # Returns the repository whose commit gets the status, or `nil` without `--status`.
      def status_repository(project : String) : Repository?
        return unless status?
        raise Error.new("--status requires --clean or --revision, so that the status describes a commit") unless @revision
        Repository.resolve(Git.push_url(project)) || raise Error.new("--status requires a push remote on GitHub or gitlab.com")
      end

      # Yields the project, or a checkout of the revision when there is one.
      def open(project : String, stdout : IO, stderr : IO, & : Workspace ->) : Nil
        # The path of a checkout has no secrets of its own.
        secrets = SecretStore.new(project)
        if revision = @revision
          config = committed_config(project)
          CleanCheckout.open(project, revision) do |checkout|
            builder = Builder.new(checkout.project, config, stdout: stdout, stderr: stderr)
            manifest = Path[builder.config_path].relative_to(builder.root).to_s
            cache = CacheStore.new(checkout.project, manifest, stderr, checkout.tree, @image)
            container = @image.try { |image| Container.new(image, checkout.tree) }
            environment = Git.environment
            @ref.try { |ref| environment["PACKAGER_REF"] = ref }
            yield Workspace.new(builder, secrets, environment, checkout.commit, cache, container)
          end
        else
          yield Workspace.new(Builder.new(project, @config, stdout: stdout, stderr: stderr), secrets)
        end
      end
    end

    # Options of the commands that follow a remote.
    private class RunnerSettings < RunSettings
      @remote : String? = nil
      @branches = [] of String
      @interval : Time::Span? = nil

      def interval : Time::Span
        @interval || Runner::DEFAULT_INTERVAL
      end

      protected def merge(config : Config) : Nil
        super
        @interval ||= config.runner.interval
      end

      # Registers all options of a runner.
      def register_runner(options : OptionParser) : Nil
        options.on("--branch BRANCH", "Branch to watch; repeat for several (default: the default branch of the remote)") do |value|
          @branches << value unless @branches.includes?(value)
        end
        options.on("--remote REMOTE", "Remote to watch (default: the only one, or origin)") { |value| @remote = value }
        options.on("--interval SECONDS", "Time between two looks at the remote (default: #{Runner::DEFAULT_INTERVAL.total_seconds.to_i})") do |value|
          minimum = Runner::MINIMUM_INTERVAL.total_seconds.to_i
          seconds = value.to_i? || 0
          raise Error.new("--interval must be a whole number of at least #{minimum}: #{value.inspect}") if seconds < minimum
          @interval = seconds.seconds
        end
        register_common(options)
      end

      # Returns the remote for the runner of *workflow* in *project*.
      def remote(project : String, workflow : String, cancellation : Cancellation) : RemoteBranches
        top, _ = Git.locate(project)
        RemoteBranches.new(top, RemoteBranches.remote(top, @remote), RunnerService.unit_name(project, workflow), cancellation)
      end

      # Returns the branches to watch on *remote*.
      #
      # Raises `Error` when one of them does not exist there.
      def existing_branches(remote : RemoteBranches) : Array(String)
        return [remote.default] if @branches.empty?
        @branches.each do |branch|
          raise Error.new("invalid branch name #{branch.inspect}") unless valid_branch?(branch)
        end
        missing = @branches - remote.tips(@branches).keys
        raise Error.new("not on #{remote.remote}: #{missing.join(", ")}") unless missing.empty?
        @branches
      end

      # Returns the branches given with `--branch`.
      def branches : Array(String)
        raise Error.new("runner watch requires --branch") if @branches.empty?
        @branches
      end

      # Returns the repository that gets the commit statuses, or `nil` without `--status`.
      def status_repository(remote : RemoteBranches) : Repository?
        return unless status?
        remote.repository || raise Error.new("--status requires a remote on GitHub or gitlab.com")
      end

      # Returns the arguments that `#register_runner` parses back to the same
      # options, with the *remote* and *branches* that were found.
      def runner_arguments(project : String, remote : RemoteBranches, branches : Array(String)) : Array(String)
        arguments = ["--remote", remote.remote]
        branches.each { |branch| arguments << "--branch" << branch }
        arguments << "--interval" << interval.total_seconds.to_i.to_s unless interval == Runner::DEFAULT_INTERVAL
        arguments + common_arguments(project)
      end

      private def valid_branch?(name : String) : Bool
        return false if name.starts_with?('-') || !name.valid_encoding?
        Command.run("git", ["check-ref-format", "refs/heads/#{name}"]).status.success?
      end
    end

    # Steps and hooks that need `packager` run the executable *packager*.
    def initialize(
      @args : Array(String),
      @stdout : IO = STDOUT,
      @stderr : IO = STDERR,
      @stdin : IO = STDIN,
      @packager : String = Process.executable_path || "packager",
    )
      @exit_status = 0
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
      when "check"
        check(args)
      when "build"
        build(args)
      when "ci"
        ci(args)
      when "run"
        workflow(args)
      when "hook"
        hook(args)
      when "timer"
        timer(args)
      when "runner"
        runner(args)
      when "package"
        package(args)
      when "secret"
        secret(args)
      when "schema"
        schema(args)
      when "config"
        config(args)
      when "skill"
        skill(args)
      when "inspect"
        inspect(args)
      when "verify"
        verify(args)
      when "merge"
        merge(args)
      else
        raise Error.new("unknown command #{command.inspect}; run `packager --help`")
      end
      @exit_status
    rescue ex : Interrupted
      @stderr.puts("packager: #{ex.message}")
      ex.exit_status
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
      formats = Config.load.init.formats || Builder::FORMATS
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
                   InteractiveInit.new(Gum.new).manifest(package_name, version, formats)
                 else
                   Manifest.new(package_name, version).tap do |defaults|
                     defaults.formats = formats.dup
                     defaults.files = DefaultSelection::FILES.dup
                   end
                 end
      DefaultSelection.map_documents(manifest, root)
      manifest.validate!
      ManifestFile.write(config, manifest)
      @stdout.puts("created #{config}")
      @stdout.puts("edit files and dependencies, then run `packager build #{project}`")
    end

    private def check(args : Array(String)) : Nil
      config : String? = nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager check [PROJECT] [--config PATH] [--json]"
        options.on("--config PATH", "Manifest path relative to the project") { |value| config = value }
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("check accepts at most one project directory") if args.size > 1
      builder = Builder.new(args[0]? || ".", config, stdout: @stdout, stderr: @stderr)
      return @stdout.puts(check_json(builder)) if json

      @stdout.puts("valid: #{builder.config_path}")
      @stdout.puts("package: #{builder.manifest.name} #{builder.manifest.version}")
      @stdout.puts("formats: #{builder.formats.join(", ")}")
      @stdout.puts("platforms: #{builder.platforms.join(", ")}") unless builder.platforms.empty?
      builder.manifest.repository.try { |repository| @stdout.puts("repository: #{repository}") }
    end

    private def build(args : Array(String)) : Nil
      settings = BuildSettings.new
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager build [PROJECT] [--config PATH] [--output DIR] [--format FORMAT] [--platform PLATFORM] [--json]"
        settings.register(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts(parser)
        return
      end
      raise Error.new("build accepts at most one project directory") if args.size > 1
      report = Cancellation.trap do |cancellation|
        builder = settings.builder(args[0]? || ".", log(settings.json?), @stderr, cancellation)
        Report.new(builder.manifest, builder.build, builder.install_script)
      end
      report.write(@stdout, settings.json?)
    end

    private def ci(args : Array(String)) : Nil
      settings = BuildSettings.new
      tag : String? = nil
      reproducible = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager ci [PROJECT] [--tag TAG] [--reproducible] [--config PATH] [--output DIR] [--format FORMAT] [--platform PLATFORM] [--json]"
        options.on("--tag TAG", "Fail unless TAG is the manifest version, with or without a leading v") { |value| tag = value }
        options.on("--reproducible", "Build twice and fail when the artifacts differ") { reproducible = true }
        settings.register(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts(parser)
        return
      end
      raise Error.new("ci accepts at most one project directory") if args.size > 1
      reporter = Reporter.detect(@stderr)
      annotate(reporter) do
        log = log(settings.json?)
        report = Cancellation.trap do |cancellation|
          builder = settings.builder(args[0]? || ".", log, @stderr, cancellation)
          Report.new(builder.manifest, CI.new(builder, tag, reproducible, log).run, builder.install_script)
        end
        reporter.try(&.publish(report))
        report.write(@stdout, settings.json?)
      end
    end

    private def workflow(args : Array(String)) : Nil
      settings = RunSettings.new
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager run NAME [PROJECT] [OPTIONS]\n       packager run --list [PROJECT] [OPTIONS]"
        settings.register(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts(parser)
        return
      end
      # Group markers must share a stream with the step output to stay in order.
      reporter = Reporter.detect(@stdout) unless settings.list? || settings.dry_run?
      annotate(reporter) do
        name = settings.list? ? nil : args.shift?
        raise Error.new("run requires a workflow name; use packager run --list to see the available workflows") unless settings.list? || name
        raise Error.new("run accepts at most one project directory") if args.size > 1
        project = args[0]? || "."
        raise Error.new("--json requires --list") if settings.json? && !settings.list?
        raise Error.new("--input cannot be combined with --list") if settings.list? && !settings.inputs.empty?
        if settings.status? && (settings.list? || settings.dry_run?)
          raise Error.new("--status cannot be combined with --list or --dry-run")
        end
        unless settings.list?
          settings.apply_user_config(checkout: !settings.revision.nil?) do
            configured_repository(project) unless settings.dry_run?
          end
        end
        settings.check_container!
        repository = settings.status_repository(project)
        Cancellation.trap do |cancellation|
          settings.open(project, @stdout, @stderr) do |workspace|
            if name
              runner = workspace.runner(@stdout, @stderr, reporter, @packager, cancellation, settings.jobs, settings.inputs)
              if settings.dry_run?
                runner.preview(name)
              elsif repository && (commit = workspace.commit)
                CommitStatus.new(repository, commit, name).track(@stderr) { runner.run(name) }
              else
                runner.run(name)
              end
            else
              list_workflows(workspace.builder.manifest.workflows, settings.json?)
            end
          end
        end
      end
    end

    private def list_workflows(workflows : Hash(String, Workflow), json : Bool) : Nil
      return @stdout.puts(workflows_json(workflows)) if json

      if workflows.empty?
        @stdout.puts("no workflows defined")
        return
      end
      width = workflows.keys.max_of(&.size)
      workflows.each do |name, workflow|
        @stdout.puts("#{name.ljust(width)}  #{workflow.description}".rstrip)
        workflow.inputs.each do |input_name, input|
          value = input.default.try { |default| "=#{default}" }
          @stdout.puts("#{" " * width}    --input #{input_name}#{value}  #{input.description}".rstrip)
        end
      end
    end

    private def check_json(builder : Builder) : String
      manifest = builder.manifest
      {
        "path"        => builder.config_path,
        "name"        => manifest.name,
        "version"     => manifest.version,
        "description" => manifest.description,
        "formats"     => builder.formats,
        "platforms"   => builder.platforms,
        "repository"  => manifest.repository,
        "package"     => {"release" => manifest.package.release, "secrets" => manifest.package.secrets},
      }.to_pretty_json
    end

    # Leaves out environment values, which may be private to the project.
    private def workflows_json(workflows : Hash(String, Workflow)) : String
      workflows.map do |name, workflow|
        {
          "name"        => name,
          "description" => workflow.description,
          "needs"       => workflow.needs,
          "matrix"      => workflow.matrix,
          "inputs"      => workflow.inputs.transform_values { |input| {"description" => input.description, "default" => input.default} },
          "secrets"     => workflow.secrets,
          "steps"       => workflow.steps.map { |step| {"name" => step.name, "run" => step.run} },
        }
      end.to_pretty_json
    end

    private def timers_json(timers : Array(Timer::Entry)) : String
      timers.map do |timer|
        {
          "unit"     => timer.unit,
          "workflow" => timer.workflow,
          "project"  => timer.project,
          "missing"  => !Dir.exists?(timer.project),
          "schedule" => timer.schedule,
          "next_run" => timer.next_run,
          "last_run" => timer.last_run.to_s.downcase,
          "changed"  => timer.changed,
        }
      end.to_pretty_json
    end

    private def runners_json(runners : Array(RunnerService::Entry)) : String
      runners.map do |runner|
        {
          "unit"     => runner.unit,
          "workflow" => runner.workflow,
          "project"  => runner.project,
          "missing"  => !Dir.exists?(runner.project),
          "remote"   => runner.remote,
          "branches" => runner.branches,
          "active"   => runner.active,
          "runs"     => runner.runs,
          "changed"  => runner.changed,
        }
      end.to_pretty_json
    end

    private def hook(args : Array(String)) : Nil
      case action = args.shift?
      when "install"
        install_hook(args)
      when "uninstall"
        uninstall_hook(args)
      when "show"
        show_hook(args)
      when "pre-push"
        # Called by the installed hook.
        pre_push(args)
      when "after-push"
        # Started in the background by pre-push.
        after_push(args)
      when "report"
        # Started in the background by pre-push.
        report_status(args)
      when "pre-commit"
        pre_commit(args)
      when nil, "--help", "-h"
        @stdout.puts "Usage: packager hook install NAME [PROJECT] [OPTIONS]"
        @stdout.puts "       packager hook install --rules [PROJECT] [OPTIONS]"
        @stdout.puts "       packager hook install --pre-commit [PROJECT]"
        @stdout.puts "       packager hook uninstall [--pre-commit] [PROJECT]"
        @stdout.puts "       packager hook show [PROJECT] [--pre-commit] [--json]"
      else
        raise Error.new("unknown hook command #{action.inspect}; use packager hook install, uninstall or show")
      end
    end

    private def install_hook(args : Array(String)) : Nil
      settings = RunSettings.new
      rules = false
      pre_commit = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager hook install NAME [PROJECT] [OPTIONS]\n       packager hook install --rules [PROJECT] [OPTIONS]\n       packager hook install --pre-commit [PROJECT]"
        options.on("--rules", "Run the workflows that the manifest's pushes select for each pushed ref") { rules = true }
        options.on("--pre-commit", "Run the commands of the user configuration before each commit") { pre_commit = true }
        settings.register_common(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts parser
        return
      end

      if pre_commit
        raise Error.new("--pre-commit cannot be combined with --rules") if rules
        raise Error.new("--pre-commit accepts only a project directory") if args.size > 1
        path = PreCommitHook.install(args[0]? || ".", @packager)
        @stdout.puts("installed #{path}")
        @stdout.puts("commits now run the pre_commit commands of #{Config.path}")
        return
      end

      name = args.shift? unless rules
      unless name || rules
        raise Error.new("hook install requires a workflow name; use packager run --list to see the available workflows")
      end
      raise Error.new("hook install accepts at most one project directory") if args.size > 1
      project = args[0]? || "."
      settings.apply_user_config(checkout: true) { configured_repository(project) }

      # Reports an unknown workflow now instead of at the next push.
      settings.open(project, @stdout, @stderr) do |workspace|
        manifest = workspace.builder.manifest
        if name
          WorkflowPlan.new(manifest.workflows, name, settings.inputs)
        else
          check_push_rules(manifest, settings.inputs)
        end
      end
      Cancellation.trap { |cancellation| settings.pull_image(@stderr, cancellation) }

      path = PushHook.install(project, name, @packager, settings.common_arguments(project))
      @stdout.puts "installed #{path}"
      if name
        @stdout.puts "every push now runs the workflow #{name} first; packager hook uninstall stops that"
      else
        @stdout.puts "every push now runs the workflows that the manifest's pushes select; packager hook uninstall stops that"
      end
    end

    private def check_push_rules(manifest : Manifest, inputs : Hash(String, String)) : Nil
      raise Error.new("hook install --rules requires pushes in the manifest") if manifest.pushes.empty?
      names = manifest.pushes.flat_map(&.workflows).uniq!
      declared = names.flat_map do |name|
        accepted = accepted_inputs(manifest, name, inputs)
        WorkflowPlan.new(manifest.workflows, name, accepted)
        accepted.keys
      end
      inputs.each_key do |input|
        raise Error.new("no workflow in the manifest's pushes has an input #{input.inspect}") unless declared.includes?(input)
      end
    end

    # One hook serves several workflows, so each gets only the inputs it declares.
    private def accepted_inputs(manifest : Manifest, name : String, inputs : Hash(String, String)) : Hash(String, String)
      workflows = manifest.workflows
      planned = Workflow.order(workflows, name)
      inputs.select { |input, _| planned.any? { |workflow| workflows[workflow].inputs.has_key?(input) } }
    end

    private def pushed_workflows(manifest : Manifest, ref : String, phase : PushRule::Phase) : Array(String)
      manifest.pushes.select { |rule| rule.phase == phase && rule.match?(ref) }.flat_map(&.workflows).uniq!
    end

    private def uninstall_hook(args : Array(String)) : Nil
      help = false
      pre_commit = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager hook uninstall [--pre-commit] [PROJECT]"
        options.on("--pre-commit", "Remove the pre-commit hook instead of the push hook") { pre_commit = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("hook uninstall accepts at most one project directory") if args.size > 1
      project = args[0]? || "."
      path = pre_commit ? PreCommitHook.uninstall(project) : PushHook.uninstall(project)
      @stdout.puts("removed #{path}")
    end

    private def show_hook(args : Array(String)) : Nil
      json = false
      help = false
      pre_commit = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager hook show [PROJECT] [options]"
        options.on("--pre-commit", "Show only the pre-commit hook") { pre_commit = true }
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      raise Error.new("hook show accepts at most one project directory") if args.size > 1

      project = args[0]? || "."
      installed = PreCommitHook.installed(project) if pre_commit || !json
      return @stdout.puts(pre_commit_json(installed)) if json && pre_commit
      hook = PushHook.installed(project) unless pre_commit
      return @stdout.puts(hook_json(hook)) if json
      if installed
        path, origin = installed
        @stdout.puts(path)
        case origin
        in .packager? then @stdout.puts("  runs      pre_commit of #{Config.path}")
        in .changed?  then @stdout.puts("  note      the hook was changed after its installation")
        in .foreign?  then @stdout.puts("  note      the hook was not installed by Packager")
        end
      end
      if pre_commit
        @stdout.puts("no pre-commit hook is installed") unless installed
        return
      end
      return @stdout.puts("no push hook is installed") unless hook
      @stdout.puts(hook.path)
      case hook.origin
      in .packager?
        @stdout.puts("  runs      #{hook.workflow || "the push rules of the manifest"}")
        @stdout.puts("  project   #{hook.project}")
      in .changed?
        @stdout.puts("  note      the hook was changed after its installation")
      in .foreign?
        @stdout.puts("  note      the hook was not installed by Packager")
      end
    end

    private def pre_commit_json(installed : {String, HookFile::Origin}?) : String
      return "null" unless installed
      {path: installed[0], origin: installed[1].to_s.downcase}.to_pretty_json
    end

    private def hook_json(hook : PushHook::Installed?) : String
      return "null" unless hook
      {
        path:     hook.path,
        origin:   hook.origin.to_s.downcase,
        workflow: hook.workflow,
        project:  hook.project,
      }.to_pretty_json
    end

    private def timer(args : Array(String)) : Nil
      case action = args.shift?
      when "install"
        install_timer(args)
      when "uninstall"
        uninstall_timer(args)
      when "list"
        list_timers(args)
      when nil, "--help", "-h"
        @stdout.puts("Usage: packager timer install NAME [PROJECT] --schedule WHEN [OPTIONS]\n       packager timer uninstall NAME [PROJECT]\n       packager timer list [--json]")
      else
        raise Error.new("unknown timer command #{action.inspect}; use packager timer install, uninstall or list")
      end
    end

    private def install_timer(args : Array(String)) : Nil
      settings = RunSettings.new
      schedules = [] of String
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager timer install NAME [PROJECT] --schedule WHEN [OPTIONS]"
        options.on("--schedule WHEN", "When to run, as a systemd calendar expression such as daily or 'Mon..Fri 09:00'") do |value|
          schedules << value
        end
        settings.register_unattended(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts(parser)
        return
      end
      name = args.shift? || raise Error.new("timer install requires a workflow name; use packager run --list to see the available workflows")
      raise Error.new("timer install accepts at most one project directory") if args.size > 1
      raise Error.new("timer install accepts --schedule only once") if schedules.size > 1
      schedule = schedules.first?.presence || raise Error.new("timer install requires --schedule, for example --schedule daily")
      project = args[0]? || "."
      settings.apply_user_config(checkout: !settings.revision.nil?) { configured_repository(project) }
      settings.check_container!
      settings.status_repository(project)
      # Reports an unknown workflow now rather than at the first run.
      settings.open(project, @stdout, @stderr) { |workspace| WorkflowPlan.new(workspace.builder.manifest.workflows, name, settings.inputs) }
      Cancellation.trap { |cancellation| settings.pull_image(@stderr, cancellation) }
      path = Timer.install(project, name, schedule, @packager, settings.unattended_arguments(project))
      @stdout.puts("installed #{path}")
      @stdout.puts("#{name} now runs on the schedule #{schedule}; packager timer list shows the next run")
    end

    private def uninstall_timer(args : Array(String)) : Nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager timer uninstall NAME [PROJECT]"
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      name = args.shift? || raise Error.new("timer uninstall requires a workflow name; use packager timer list to see the installed timers")
      raise Error.new("timer uninstall accepts at most one project directory") if args.size > 1
      Timer.uninstall(args[0]? || ".", name, @stderr).each { |path| @stdout.puts("removed #{path}") }
    end

    private def list_timers(args : Array(String)) : Nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager timer list [--json]"
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("timer list accepts no arguments") unless args.empty?
      timers = Timer.list
      return @stdout.puts(timers_json(timers)) if json

      @stdout.puts("no timers are installed") if timers.empty?
      timers.each do |timer|
        @stdout.puts("#{timer.workflow} in #{timer.project}")
        @stdout.puts("  schedule  #{timer.schedule}")
        @stdout.puts("  next run  #{timer.next_run || (timer.last_run.running? ? "known after the current run" : "none")}")
        @stdout.puts("  last run  #{timer.last_run.to_s.downcase}")
        @stdout.puts("  unit      #{timer.unit}")
        @stdout.puts("  note      a unit file was changed or removed after the installation; the schedule may differ") if timer.changed
        @stdout.puts("  note      the project directory no longer exists") unless Dir.exists?(timer.project)
      end
    end

    private def runner(args : Array(String)) : Nil
      case action = args.shift?
      when "install"
        install_runner(args)
      when "uninstall"
        uninstall_runner(args)
      when "list"
        list_runners(args)
      when "watch"
        # Called by the installed service.
        watch_remote(args)
      when nil, "--help", "-h"
        @stdout.puts("Usage: packager runner install NAME [PROJECT] [OPTIONS]\n       packager runner uninstall NAME [PROJECT]\n       packager runner list [--json]")
      else
        raise Error.new("unknown runner command #{action.inspect}; use packager runner install, uninstall or list")
      end
    end

    private def install_runner(args : Array(String)) : Nil
      settings = RunnerSettings.new
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager runner install NAME [PROJECT] [OPTIONS]"
        settings.register_runner(options)
      end
      parser.parse(args)
      if settings.help?
        @stdout.puts(parser)
        return
      end
      name = args.shift? || raise Error.new("runner install requires a workflow name; use packager run --list to see the available workflows")
      raise Error.new("runner install accepts at most one project directory") if args.size > 1
      project = args[0]? || "."
      # Reports an unknown workflow now rather than at the next commit.
      settings.open(project, @stdout, @stderr) { |workspace| WorkflowPlan.new(workspace.builder.manifest.workflows, name, settings.inputs) }
      remote = settings.remote(project, name, Cancellation.new)
      settings.apply_user_config(checkout: true) { remote.repository }
      settings.status_repository(remote)
      branches = settings.existing_branches(remote)
      Cancellation.trap { |cancellation| settings.pull_image(@stderr, cancellation) }
      path = RunnerService.install(project, name, remote.remote, branches, @packager, settings.runner_arguments(project, remote, branches))
      @stdout.puts("installed #{path}")
      @stdout.puts("#{name} now runs for new commits on #{branches.join(", ")} of #{remote.remote}; packager runner list shows the results")
    end

    private def uninstall_runner(args : Array(String)) : Nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager runner uninstall NAME [PROJECT]"
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      name = args.shift? || raise Error.new("runner uninstall requires a workflow name; use packager runner list to see the installed runners")
      raise Error.new("runner uninstall accepts at most one project directory") if args.size > 1
      @stdout.puts("removed #{RunnerService.uninstall(args[0]? || ".", name, @stderr)}")
    end

    private def list_runners(args : Array(String)) : Nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager runner list [--json]"
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("runner list accepts no arguments") unless args.empty?
      runners = RunnerService.list
      return @stdout.puts(runners_json(runners)) if json

      @stdout.puts("no runners are installed") if runners.empty?
      runners.each do |runner|
        @stdout.puts("#{runner.workflow} in #{runner.project}")
        @stdout.puts("  state     #{runner.active ? "watching #{runner.remote}" : "not running"}")
        runner.branches.each do |branch|
          run = runner.runs[branch]?
          result = run ? "#{run.commit[0, 12]} #{run.result.to_s.downcase} at #{run.finished.to_local.to_s("%F %T")}" : "nothing tested yet"
          @stdout.puts("  branch    #{branch}: #{result}")
        end
        @stdout.puts("  unit      #{runner.unit}")
        @stdout.puts("  note      the unit file was changed after the installation; the branches may differ") if runner.changed
        @stdout.puts("  note      the project directory no longer exists") unless Dir.exists?(runner.project)
      end
    end

    private def watch_remote(args : Array(String)) : Nil
      settings = RunnerSettings.new
      OptionParser.parse(args) { |options| settings.register_runner(options) }
      raise Error.new("runner watch is run by systemd; use packager runner install") unless args.size == 2
      name, project = args
      state = RunnerState.load(RunnerState.path(RunnerService.unit_name(project, name)))
      Cancellation.trap do |cancellation|
        remote = settings.remote(project, name, cancellation)
        runner = Runner.new(name, remote, settings.branches, state, @stderr, settings.status_repository(remote), cancellation)
        # A failed pull ends the service, which systemd restarts, instead of failing a commit.
        settings.pull_image(@stderr, cancellation)
        runner.watch(settings.interval) do |commit|
          settings.revision = commit
          settings.open(project, @stdout, @stderr) do |workspace|
            workspace.runner(@stdout, @stderr, nil, @packager, cancellation, settings.jobs, settings.inputs).run(name)
          end
        end
      end
    end

    private def pre_push(args : Array(String)) : Nil
      settings = RunSettings.new
      OptionParser.parse(args) { |options| settings.register_common(options) }
      # Git adds the name and the URL of the remote. A hook for the manifest's
      # push rules names no workflow.
      name = args.shift? if args.size == 4
      raise Error.new("hook pre-push is run by git; use packager hook install") unless args.size == 3
      project, _, url = args

      # The project itself may be missing from the working tree.
      top, _ = Git.locate(project)
      updates = PushHook.updates(top, @stdin)
      updates = updates.uniq(&.commit) if name
      results = [] of {String, String, String}
      background = [] of PushHook::Update
      Cancellation.trap do |cancellation|
        updates.each do |update|
          settings.revision = update.commit
          settings.ref = update.ref
          # Standard output belongs to git push.
          settings.open(project, @stderr, @stderr) do |workspace|
            manifest = workspace.builder.manifest
            names = name ? [name] : pushed_workflows(manifest, update.ref, :before)
            names.each do |workflow|
              @stderr.puts "packager: running #{workflow} for #{update.commit[0, 12]}"
              inputs = name ? settings.inputs : accepted_inputs(manifest, workflow, settings.inputs)
              elapsed = Time.measure do
                workspace.runner(@stderr, @stderr, nil, @packager, cancellation, settings.jobs, inputs).run(workflow)
              end
              results << {workflow, update.commit, "Passed in #{CommitStatus.duration(elapsed)}"}
            end
            background << update unless name || pushed_workflows(manifest, update.ref, :after).empty?
          end
        rescue ex : NotFound
          # A commit without the manifest has no push rules.
          raise ex if name
          @stderr.puts "packager: no workflows for #{update.ref}: #{update.commit[0, 12]} has no manifest"
        end
      end

      background.each { |update| start_after_push(top, project, url, update, settings) }
      return if results.empty? || !settings.status?
      if repository = Repository.resolve(url)
        results.group_by(&.[0]).each do |workflow, passed|
          start_report(top, repository, workflow, passed.map { |_, commit, description| {commit, description} }.uniq!(&.[0]))
        end
      else
        @stderr.puts "packager: no commit status, the remote is not on GitHub or gitlab.com"
      end
    end

    private def start_after_push(top : String, project : String, url : String, update : PushHook::Update, settings : RunSettings) : Nil
      command = [@packager, "hook", "after-push"] + settings.common_arguments(project)
      command.push("--", File.expand_path(project), url, update.ref, update.id, update.commit)
      log = start_detached(top, "packager-push.log", command)
      @stderr.puts "packager: more workflows for #{update.ref} run after the push; their output is in #{log}"
    end

    private def after_push(args : Array(String)) : Nil
      settings = RunSettings.new
      OptionParser.parse(args) { |options| settings.register_common(options) }
      raise Error.new("hook after-push is run by the push hook; use packager hook install") unless args.size == 5
      project, url, ref, id, commit = args
      settings.revision = commit
      settings.ref = ref
      top, _ = Git.locate(project)
      repository = Repository.resolve(url) if settings.status?
      failures = [] of String

      Cancellation.trap do |cancellation|
        PushArrival.wait(top, url, ref, id, cancellation)
        settings.open(project, @stdout, @stderr) do |workspace|
          manifest = workspace.builder.manifest
          pushed_workflows(manifest, ref, :after).each do |name|
            @stderr.puts "#{Time.utc.to_rfc3339} running #{name} for #{ref} at #{commit[0, 12]}"
            runner = workspace.runner(@stdout, @stderr, nil, @packager, cancellation, settings.jobs,
              accepted_inputs(manifest, name, settings.inputs))
            begin
              if repository
                CommitStatus.new(repository, commit, name).track(@stderr) { runner.run(name) }
              else
                runner.run(name)
              end
              @stderr.puts "#{Time.utc.to_rfc3339} #{name} passed"
            rescue error : Interrupted
              raise error
            rescue error : Error
              # The workflows are independent, so the others still run.
              failures << "#{name}: #{error.message}"
            end
          end
        end
      end
      raise Error.new(failures.join('\n')) unless failures.empty?
    end

    # Starts *command* so that it outlives the push, and returns the path of its log.
    private def start_detached(top : String, log_name : String, command : Array(String)) : String
      log = Git.path(top, log_name)
      # A session of its own keeps the process alive when the terminal closes.
      Process.find_executable("setsid").try { |setsid| command = [setsid] + command }
      # An earlier process may still be writing, so only a large log starts over.
      File.write(log, "") if (File.info?(log).try(&.size) || 0) > REPORT_LOG_LIMIT
      File.open(log, "a") do |file|
        Process.new(command.first, command[1..], env: Git.environment, chdir: "/",
          input: Process::Redirect::Close, output: file, error: file)
      end
      log
    end

    # The host accepts a status only after the push, which waits for the hook to end.
    private def start_report(top : String, repository : Repository, name : String, results : Array({String, String})) : Nil
      command = [@packager, "hook", "report", "--", repository.host, repository.owner, repository.name, name]
      results.each { |commit, description| command << commit << description }
      log = start_detached(top, "packager-status.log", command)
      @stderr.puts("packager: the commit status follows after the push; problems are logged to #{log}")
    end

    private def report_status(args : Array(String)) : Nil
      args.shift if args.first? == "--"
      raise Error.new("hook report is run by the push hook; use packager run --status") if args.size < 6 || args.size.odd?
      host, owner, repository, name = args
      patience = CommitStatus::PATIENCE
      failures = args[4..].each_slice(2).compact_map do |(commit, description)|
        CommitStatus.new(Repository.new(host, owner, repository), commit, name)
          .post_when_available(CommitStatus::State::Success, description, patience)
        nil
      rescue ex : Error
        # The push itself failed, so the other commits will not arrive either.
        patience = Time::Span.zero if ex.is_a?(CommitStatus::Unavailable)
        "#{Time.utc.to_rfc3339} #{ex.message}"
      end.to_a
      raise Error.new(failures.join('\n')) unless failures.empty?
    end

    # Reports a failure to the CI service before the command exits.
    private def annotate(reporter : Reporter?, & : ->) : Nil
      yield
    rescue ex : Error | IO::Error
      reporter.try(&.error(ex.message || ex.class.name))
      raise ex
    end

    # Keeps stdout free for the JSON document.
    private def log(json : Bool) : IO
      json ? @stderr : @stdout
    end

    # Runs the user's pre-commit commands in the repository of the working directory.
    private def pre_commit(args : Array(String)) : Nil
      raise Error.new("hook pre-commit accepts no arguments") unless args.empty?
      commands = Config.load.pre_commit
      root = Git.locate(".")[0]
      Cancellation.trap do |cancellation|
        @exit_status = PreCommitHook.run(root, commands, cancellation, @stderr)
      end
    end

    # Returns the repository whose commit status a configured `run.status` sets,
    # or `nil` when *project* has no remote on a supported host.
    private def configured_repository(project : String) : Repository?
      Repository.resolve(Git.push_url(project))
    rescue Error
      nil
    end

    private def config(args : Array(String)) : Nil
      help = false
      json = false
      schema = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager config [--json | --schema]"
        options.on("--json", "Write the values in effect as JSON") { json = true }
        options.on("--schema", "Print the JSON Schema of the user configuration") { schema = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      raise Error.new("config accepts no arguments") unless args.empty?
      return @stdout.puts(ConfigSchema.document.to_pretty_json) if schema

      config = Config.load
      return @stdout.puts(config_json(config)) if json
      note = " (not present, defaults apply)" unless File.exists?(Config.path)
      @stdout.puts("#{Config.path}#{note}")
      commands = config.pre_commit.map { |command| Process.quote(command) }
      {
        "run.jobs"        => (config.run.jobs || 1).to_s,
        "run.container"   => config.run.container || "none",
        "run.status"      => (config.run.status || false).to_s,
        "runner.interval" => "#{(config.runner.interval || Runner::DEFAULT_INTERVAL).total_seconds.to_i}s",
        "package.command" => config.package.command.try { |command| Process.quote(command) } || "none",
        "init.formats"    => (config.init.formats || Builder::FORMATS).join(", "),
        "pre_commit"      => commands.empty? ? "none" : commands.join("\n" + " " * 19),
      }.each { |field, value| @stdout.puts("  #{field.ljust(15)}  #{value}") }
    end

    private def config_json(config : Config) : String
      {
        path:   Config.path,
        exists: File.exists?(Config.path),
        run:    {
          jobs:      config.run.jobs || 1,
          container: config.run.container,
          status:    config.run.status || false,
        },
        runner:     {interval: (config.runner.interval || Runner::DEFAULT_INTERVAL).total_seconds.to_i},
        init:       {formats: config.init.formats || Builder::FORMATS},
        package:    {command: config.package.command},
        pre_commit: config.pre_commit,
      }.to_pretty_json
    end

    private def package(args : Array(String)) : Nil
      level : String? = nil
      release : Bool? = nil
      config : String? = nil
      local = false
      dry_run = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager package [PROJECT] [OPTIONS]\n\nReleases the project with the package.command of the user configuration."
        options.on("--level LEVEL", "Release this level: #{ReleaseCommand::LEVELS.join(", ")} (default: the command decides)") { |value| level = value }
        options.on("--release", "Also publish a release (default: package.release of the manifest)") { release = true }
        options.on("--no-release", "Publish no release, whatever the manifest says") { release = false }
        options.on("--local", "Only build the packages; release nothing") { local = true }
        options.on("--config PATH", "Manifest path relative to the project") { |value| config = value }
        options.on("--dry-run", "Show the command and the secrets without running it") { dry_run = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      raise Error.new("package accepts at most one project directory") if args.size > 1

      builder = Builder.new(args[0]? || ".", config, stdout: @stdout, stderr: @stderr)
      command = Config.load.package.command
      raise Error.new("no command to release with; set package.command in #{Config.path}") unless command
      settings = builder.manifest.package
      publish = release.as?(Bool)
      publish = settings.release && !local if publish.nil?
      release_command = ReleaseCommand.new(command, builder.root, level, publish, local)
      secrets = SecretStore.new(builder.root)
      if dry_run
        @stdout.puts("#{Process.quote(release_command.arguments)} (in #{builder.root})")
        settings.secrets.each { |name| @stdout.puts("  secret #{name}: #{secrets[name]? ? "set" : "missing"}") }
        return
      end
      values = secrets.fetch(settings.secrets)
      Cancellation.trap { |cancellation| release_command.run(values, @stdout, @stderr, cancellation) }
    end

    private def secret(args : Array(String)) : Nil
      case action = args.shift?
      when "set"
        set_secret(args)
      when "unset"
        unset_secret(args)
      when "list"
        list_secrets(args)
      when "exec"
        exec_with_secrets(args)
      when nil, "--help", "-h"
        @stdout.puts("Usage: packager secret set NAME [PROJECT]\n       packager secret unset NAME [PROJECT]\n       packager secret list [PROJECT] [--json]\n       packager secret exec NAME... [--project PATH] -- COMMAND...")
      else
        raise Error.new("unknown secret command; use packager secret set, unset, list or exec")
      end
    end

    # The messages quote no argument, because one of them could be the value.
    private def set_secret(args : Array(String)) : Nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager secret set NAME [PROJECT]\n\nReads the value from a prompt, or from standard input when that is no terminal."
        options.on("-h", "--help", "Show this help") { help = true }
        options.invalid_option { raise Error.new("secret set has no such option; it reads the value from a prompt or standard input") }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      name = args.shift? || raise Error.new("secret set requires the name of an environment variable")
      raise Error.new("secret set accepts only the name; it reads the value from a prompt or standard input") if name.includes?('=')
      project = args.shift? || "."
      unless args.empty? && Dir.exists?(project)
        raise Error.new("secret set accepts a name and a project directory; it reads the value from a prompt or standard input")
      end
      store = SecretStore.new(project)
      store.set(name, read_secret(name))
      @stdout.puts("stored #{name} for #{store.project}")
      @stdout.puts("workflows and packages that declare it in the manifest get it when they run")
    end

    private def read_secret(name : String) : String
      input = @stdin
      return input.gets_to_end.chomp unless input.is_a?(IO::FileDescriptor) && input.tty?
      Cancellation.trap do |cancellation|
        @stderr << "Value of " << name << ": "
        @stderr.flush
        begin
          input.noecho do
            line = Channel(String?).new(1)
            spawn { line.send(input.gets(chomp: true)) }
            select
            when value = line.receive
              value || ""
            when cancellation.channel.receive?
              raise Interrupted.new(cancellation.signal || Signal::TERM)
            end
          end
        ensure
          @stderr.puts
        end
      end
    end

    private def unset_secret(args : Array(String)) : Nil
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager secret unset NAME [PROJECT]"
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      name = args.shift? || raise Error.new("secret unset requires a name; use packager secret list to see the stored ones")
      raise Error.new("secret unset accepts at most one project directory") if args.size > 1
      store = SecretStore.new(args[0]? || ".")
      store.unset(name)
      @stdout.puts("removed #{name} for #{store.project}")
    end

    private def list_secrets(args : Array(String)) : Nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager secret list [PROJECT] [--json]"
        options.on("--json", "Write machine-readable JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      return @stdout.puts(parser) if help
      raise Error.new("secret list accepts at most one project directory") if args.size > 1
      store = SecretStore.new(args[0]? || ".")
      return @stdout.puts({project: store.project, names: store.names}.to_pretty_json) if json
      return @stdout.puts("no secrets are stored for #{store.project}") if store.names.empty?
      @stdout.puts(store.project)
      store.names.each { |name| @stdout.puts("  #{name}") }
    end

    private def exec_with_secrets(args : Array(String)) : Nil
      split = args.index("--")
      command = split ? args[split + 1..] : [] of String
      names = split ? args[0...split] : args
      project = "."
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager secret exec NAME... [--project PATH] -- COMMAND...\n\nRuns a command with the named secrets in its environment and masks them in its output.\nThe command runs in the working directory, without a shell and without input."
        options.on("--project PATH", "Project whose stored secrets are used (default: the working directory)") { |value| project = value }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(names)
      return @stdout.puts(parser) if help
      raise Error.new("secret exec requires the name of at least one secret") if names.empty?
      raise Error.new("secret exec requires a command after --") if command.empty? || command.first.blank?
      if names.any?(&.includes?('='))
        raise Error.new("secret exec accepts only names; store the values with packager secret set")
      end
      names.each { |name| Workflow.validate_variable!(name, "", "secret") }
      raise Error.new("there is no project directory #{project}") unless Dir.exists?(project)
      values = SecretStore.new(project).fetch(names.uniq)
      Cancellation.trap do |cancellation|
        MaskedCommand.run(command, Dir.current, values, "the command", @stdout, @stderr, cancellation)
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
        options.banner = "Usage: packager verify ARTIFACT... [--require-checksum]"
        options.on("--require-checksum", "Fail when the SHA-256 sidecar is absent") { require_checksum = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end
      raise Error.new("verify requires at least one artifact") if args.empty?
      several = args.size > 1
      failures = args.compact_map do |argument|
        path = File.expand_path(argument)
        verify_artifact(path, require_checksum)
        nil
      rescue ex : Error | IO::Error
        message = ex.message || ex.class.name
        several ? "#{path}: #{message}" : message
      end
      raise Error.new(failures.join('\n')) unless failures.empty?
    end

    private def merge(args : Array(String)) : Nil
      project = "."
      config = nil
      json = false
      help = false
      parser = OptionParser.new do |options|
        options.banner = "Usage: packager merge ARTIFACT... [options]"
        options.on("--project PATH", "Project with the manifest (default: .)") { |value| project = value }
        options.on("--config PATH", "Manifest path relative to the project") { |value| config = value }
        options.on("--json", "Write the result as JSON") { json = true }
        options.on("-h", "--help", "Show this help") { help = true }
      end
      parser.parse(args)
      if help
        @stdout.puts(parser)
        return
      end

      merge = Merge.new(project, config)
      written = merge.run(args)
      if json
        @stdout.puts({files: written}.to_pretty_json)
        return
      end
      written.each { |path| @stdout.puts("Created #{path}") }
      if written.any? { |path| File.basename(path) == InstallScript::FILENAME }
        @stdout.puts("Install command: #{InstallScript.command(merge.manifest.repository.not_nil!)}")
      end
    end

    private def verify_artifact(path : String, require_checksum : Bool) : Nil
      sidecar_verified = Artifact.verify(path, require_checksum)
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
