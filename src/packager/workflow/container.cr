require "random/secure"
require "../system/cancellation"
require "../system/command"
require "../error"
require "./job_output"
require "./step_process"
require "../system/temporary_directory"

module Packager
  # Runs steps in podman containers that see a checkout, but nothing else of the
  # machine.
  #
  # Every step gets a fresh container, so only the files in the checkout reach
  # the next one.
  #
  # :nodoc:
  class Container
    PODMAN = "podman"
    # Where the packager executable is inside a container.
    EXECUTABLE = "/usr/local/bin/packager"
    # podman reads environment files line by line and rejects lines above 64 KiB.
    MAXIMUM_LINE = 60_000
    # Names that an environment file cannot misread as a comment or a pattern.
    PLAIN_NAME = /\A[A-Za-z_][A-Za-z0-9_]*\z/

    # Pulls *image* unless podman has it already.
    #
    # Raises `Error` when podman is missing or the image cannot be pulled.
    def self.pull(image : String, stderr : IO, cancellation : Cancellation) : Nil
      return if Command.run(PODMAN, ["image", "exists", image], cancellation: cancellation).status.success?
      stderr.puts("packager: pulling #{image}")
      Command.run!(PODMAN, ["pull", "--quiet", image], cancellation: cancellation)
    end

    # *tree* is the top directory of a checkout, which the steps may change.
    def initialize(@image : String, @tree : String)
    end

    # Yields a session for steps and afterwards makes all files in the checkout
    # deletable again.
    #
    # Steps can run *packager* only when it is given.
    def open(packager : String?, stderr : IO, cancellation : Cancellation, & : Session ->) : Nil
      Container.pull(@image, stderr, cancellation)
      directory = TemporaryDirectory.create("packager-container")
      begin
        executable = packager.try { |path| copy(path, directory) }
        session = Session.new(@image, @tree, directory, executable, stderr)
        begin
          yield session
        ensure
          session.reclaim([@tree])
        end
      ensure
        TemporaryDirectory.remove(directory)
      end
    end

    # A mounted file gets a new SELinux label, which the installed one must not.
    private def copy(packager : String, directory : String) : String
      source = Process.find_executable(packager) || raise Error.new("could not find the packager executable #{packager}")
      target = File.join(directory, "packager")
      File.copy(source, target)
      File.chmod(target, 0o755)
      target
    rescue ex : IO::Error
      raise Error.new("could not copy the packager executable: #{ex.message}")
    end

    # Runs the steps of one workflow run.
    class Session
      def initialize(@image : String, @tree : String, @directory : String, @packager : String?, @stderr : IO)
      end

      # Runs *command* in *directory* of the checkout and returns why it failed,
      # or `nil` on success.
      #
      # The container gets the variables in *env* and the values of *secrets*,
      # and can write to the file *export*. Raises `Interrupted` when cancelled.
      def run(
        command : Array(String),
        directory : String,
        env : Hash(String, String?),
        secrets : Array(String),
        export : String,
        output : JobOutput,
        limit : Time::Span?,
        cancellation : Cancellation,
      ) : String?
        name = "packager-#{Process.pid}-#{Random::Secure.hex(8)}"
        file = File.join(@directory, "#{name}.env")
        succeeded = false
        begin
          variables, inherited = variables(file, env, secrets)
          arguments = options(name, directory, export) + variables
          # The step may delete its directory, and its variables must not act on podman itself.
          failure = StepProcess.run(
            [PODMAN, "run"] + arguments + [@image] + command, "/", inherited,
            output, limit, cancellation
          )
          succeeded = failure.nil?
          failure
        ensure
          File.delete?(file)
          # The container outlives a podman command that was killed.
          remove(name) unless succeeded
        end
      end

      # Gives files that belong to other users of a container back to the current user.
      def reclaim(paths : Array(String)) : Nil
        # Without a user namespace there is nothing to map back.
        return if LibC.getuid == 0
        # A step may have replaced a parent directory by a link out of the checkout.
        paths = paths.select { |path| File.exists?(path) && File.realpath(path) == path_in_tree(path) }
        return if paths.empty?
        # Not cancellable, because an interrupted run has to clean up too.
        result = Command.run(PODMAN, ["unshare", "chown", "-hR", "0:0", "--"] + paths)
        warn("could not take over the files of the container: #{result.output.strip}") unless result.status.success?
      rescue ex : Error | IO::Error
        warn("could not take over the files of the container: #{ex.message}")
      end

      private def path_in_tree(path : String) : String
        File.join(File.realpath(@tree), Path[path].relative_to(@tree).to_s).chomp("/.")
      end

      private def options(name : String, directory : String, export : String) : Array(String)
        options = [
          "--rm", "--init", "--name", name, "--pull", "never",
          # podman would write the output to the journal without masking it.
          "--log-driver", "none",
          # Outside the container its root is the current user, who owns the checkout.
          "--user", "0:0",
          "--entrypoint=", "--workdir", directory,
          "--mount", mount(@tree, @tree, "relabel=shared"),
          # git runs outside the container later and must not find another repository here.
          "--mount", mount(File.join(@tree, ".git"), File.join(@tree, ".git"), "readonly"),
          # Only the file, because a link in its place would be read outside the container.
          "--mount", mount(export, export, "relabel=shared"),
        ]
        @packager.try { |path| options << "--mount" << mount(path, EXECUTABLE, "readonly,relabel=shared") }
        options
      end

      # podman reads the value as CSV, so quotes allow any character in a path.
      private def mount(source : String, target : String, flags : String) : String
        %(type=bind,"source=#{source.gsub('"', %(""))}","target=#{target.gsub('"', %(""))}",#{flags})
      end

      # Returns the options that pass the variables, most of them through *file*,
      # because everybody on the machine can read arguments, and the variables
      # that podman itself needs for them.
      private def variables(file : String, env : Hash(String, String?), secrets : Array(String)) : {Array(String), Hash(String, String?)}
        options = ["--env-file", file]
        inherited = {} of String => String?
        values = env.dup
        secrets.each { |name| values[name] = ENV[name]? unless values.has_key?(name) }
        File.open(file, "w", 0o600) do |io|
          values.each do |name, value|
            next unless value
            if name.matches?(PLAIN_NAME) && !value.matches?(/[\r\n]/) && name.bytesize + value.bytesize < MAXIMUM_LINE
              io << name << '=' << value << '\n'
            elsif secrets.includes?(name)
              # podman takes the value from its own environment.
              options << "--env" << name
              inherited[name] = value
            else
              options << "--env" << "#{name}=#{value}"
            end
          end
        end
        {options, inherited}
      end

      private def remove(name : String) : Nil
        result = Command.run(PODMAN, ["rm", "--force", "--time", "0", "--ignore", name])
        warn("could not remove the container #{name}: #{result.output.strip}") unless result.status.success?
      rescue ex : Error
        warn("could not remove the container #{name}: #{ex.message}")
      end

      private def warn(message : String) : Nil
        @stderr.puts("packager: #{message}")
      end
    end
  end
end
