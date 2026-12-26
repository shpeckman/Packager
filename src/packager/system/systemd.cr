require "digest/sha256"
require "./command"
require "../error"

module Packager
  # :nodoc:
  #
  # Writes, reads and controls the systemd user units that Packager installs.
  module Systemd
    enum Origin
      Missing
      Packager
      Changed
      Foreign
    end

    # The unit files of one kind of installation.
    #
    # The first line is *marker* and the second one holds the metadata *M* as
    # JSON, whose `digest` covers everything after it.
    struct UnitFormat(M)
      def initialize(@marker : String)
      end

      # Returns the content of a unit file; the block makes the metadata for a digest.
      def render(body : String, & : String -> M) : String
        metadata = yield Digest::SHA256.hexdigest(body)
        "#{@marker}\n# #{metadata.to_json}\n#{body}"
      end

      # Returns the metadata of a unit file and whether the rest is unchanged,
      # or `nil` when this format did not write the file.
      def read(path : String) : {M, Bool}?
        return unless File.info?(path, follow_symlinks: false).try(&.file?)
        marker, _, rest = File.read(path).partition('\n')
        return unless marker == @marker
        line, _, body = rest.partition('\n')
        metadata = M.from_json(line.lchop("# "))
        {metadata, metadata.digest == Digest::SHA256.hexdigest(body)}
      rescue JSON::ParseException
        nil
      end

      def origin(path : String) : Origin
        return Origin::Missing unless File.info?(path, follow_symlinks: false)
        return Origin::Foreign unless unit = read(path)
        unit[1] ? Origin::Packager : Origin::Changed
      end

      def reject_changed!(*paths : String) : Nil
        paths.each do |path|
          case origin(path)
          in .foreign? then raise Error.new("#{path} was not installed by Packager; remove it yourself")
          in .changed? then raise Error.new("#{path} was changed after its installation; remove it yourself")
          in .missing?, .packager?
          end
        end
      end
    end

    # Returns the directory of the user's unit files.
    def self.directory : String
      File.join(base_directory("XDG_CONFIG_HOME", ".config"), "systemd", "user")
    end

    # Returns the directory that the XDG variable *name* sets, or *fallback* in the home directory.
    def self.base_directory(name : String, fallback : String) : String
      # The XDG specification ignores relative paths.
      ENV[name]?.presence.try { |path| path if path.starts_with?('/') } || Path.home.join(fallback).to_s
    end

    def self.path(unit : String) : String
      File.join(directory, unit)
    end

    # Returns the names of the unit files that start with *prefix* and end with *suffix*.
    def self.units(prefix : String, suffix : String) : Array(String)
      return [] of String unless Dir.exists?(directory)
      Dir.children(directory).select { |file| file.starts_with?(prefix) && file.ends_with?(suffix) }
    end

    # Returns a unit name without suffix that is unique to *workflow* in *root*.
    def self.unit_name(prefix : String, root : String, workflow : String) : String
      "#{prefix}#{workflow}-#{Digest::SHA256.hexdigest(root)[0, 12]}"
    end

    # Returns the real path of an existing *project*, which unit files can hold.
    def self.root(project : String) : String
      root = File.realpath(project)
      raise Error.new("the project path is not valid UTF-8: #{root.inspect}") unless root.valid_encoding?
      root
    end

    # Returns the real path of *path*, whose last components may be missing.
    def self.resolve(path : String, links : Int32 = 0) : String
      return File.realpath(path) if File.exists?(path)
      raise Error.new("too many symbolic links in #{path}") if links > 40
      path = File.expand_path(path)
      parent = resolve(File.dirname(path), links + 1)
      path = File.join(parent, File.basename(path))
      return path unless File.symlink?(path)
      resolve(File.expand_path(File.readlink(path), parent), links + 1)
    end

    # Returns the absolute path of the program *name*.
    def self.executable(name : String) : String
      return name if name.starts_with?('/')
      File.expand_path(Process.find_executable(name) || raise Error.new("could not find the executable #{name}"))
    end

    # Returns the settings that run *command* with the `PATH` of this process.
    def self.command_settings(command : Array(String)) : String
      # The user manager has its own PATH, which often lacks the tools of the shell.
      path = ENV["PATH"]?.presence
      raise Error.new("PATH is not valid UTF-8: #{path.inspect}") unless path.nil? || path.valid_encoding?
      String.build do |settings|
        settings << "Environment=" << quote("PATH=#{path}") << '\n' if path
        # The colon turns off the expansion of `$` in the command.
        settings << "ExecStart=" << quote(":#{command.first}")
        command.each(within: 1..) { |argument| settings << ' ' << quote(argument) }
        settings << '\n'
      end
    end

    # Escapes *text* for a setting, where `%` starts a specifier.
    def self.escape(text : String) : String
      text.gsub('%', "%%")
    end

    # Quotes *word* for a setting that holds several words.
    def self.quote(word : String) : String
      String.build do |quoted|
        quoted << '"'
        word.each_char do |char|
          case char
          when '"', '\\'       then quoted << '\\' << char
          when '%'             then quoted << "%%"
          when .ascii_control? then quoted << "\\x" << char.ord.to_s(16).rjust(2, '0')
          else                      quoted << char
          end
        end
        quoted << '"'
      end
    end

    # Writes the unit files in *contents*, reloads systemd, enables *unit* and
    # yields to start it.
    #
    # After a failure, the files and the state of *unit* are put back as far as
    # possible and the exception is raised again.
    def self.install(unit : String, contents : Hash(String, String), & : ->) : Nil
      previous = contents.keys.to_h { |path| {path, File.exists?(path) ? File.read(path) : nil} }
      installed = !previous[path(unit)].nil?
      enabled = installed && systemctl?("is-enabled", unit)
      active = installed && systemctl?("is-active", unit)
      begin
        Dir.mkdir_p(directory)
        contents.each { |path, content| File.write(path, content) }
        systemctl("daemon-reload")
        systemctl("enable", unit)
        yield
      rescue ex : Error | IO::Error
        restore(unit, previous, enabled, active)
        raise ex
      end
    end

    # Stops and disables *unit*, yields, and deletes *files*.
    #
    # Reports to *stderr* when systemd could not reload its units afterwards.
    def self.uninstall(unit : String, files : Array(String), stderr : IO, & : ->) : Nil
      if files.includes?(path(unit))
        systemctl("disable", "--now", unit)
      else
        # systemd may still know a unit whose file was removed by hand.
        systemctl?("stop", unit)
        systemctl?("disable", unit)
      end
      yield
      files.each { |path| File.delete(path) }
      begin
        systemctl("daemon-reload")
      rescue ex : Error
        # The files are gone, so running the command again could not repeat this.
        stderr.puts("packager: #{ex.message}; run systemctl --user daemon-reload")
      end
      # Otherwise a failed run would show up on the next unit of this name.
      systemctl?("reset-failed", unit.rchop(File.extname(unit)) + ".service")
    end

    def self.properties(unit : String, *names : String) : Hash(String, String)
      output = systemctl("show", "--property=#{names.join(',')}", unit)
      output.each_line.to_h do |line|
        name, _, value = line.partition('=')
        {name, value}
      end
    end

    def self.systemctl(*arguments : String) : String
      Command.run!("systemctl", ["--user"] + arguments.to_a, env: {"LC_ALL" => "C"})
    end

    def self.systemctl?(*arguments : String) : Bool
      systemctl(*arguments)
      true
    rescue Error
      false
    end

    private def self.restore(unit : String, previous : Hash(String, String?), enabled : Bool, active : Bool) : Nil
      systemctl?("disable", "--now", unit) unless enabled
      previous.each do |path, content|
        content ? File.write(path, content) : File.delete?(path)
      rescue IO::Error
        # The first failure is the one to report.
      end
      systemctl?("daemon-reload")
      systemctl?("restart", unit) if active
    end
  end
end
