require "digest/sha256"
require "json"
require "../system/command"
require "../error"

module Packager
  # The systemd user timers that run workflows on a schedule.
  module Timer
    MARKER = "# Installed by `packager timer install`; running it again replaces this file."

    enum LastRun
      # The workflow has not run since the user manager started.
      Unknown
      Running
      Passed
      Failed
    end

    # An installed timer; *next_run* is `nil` when systemd does not plan one,
    # which is also the case while the workflow is running.
    #
    # *changed* tells that a unit file was edited or removed after the
    # installation, so that *schedule* may be outdated.
    record Entry,
      unit : String,
      workflow : String,
      project : String,
      schedule : String,
      next_run : String?,
      last_run : LastRun,
      changed : Bool

    # The second line of a unit file. The digest covers everything after it.
    private record Metadata, workflow : String, project : String, schedule : String, digest : String do
      include JSON::Serializable
    end

    private enum Origin
      Missing
      Packager
      Changed
      Foreign
    end

    # Installs and starts the timer of *workflow* in *project* and returns the path of its unit file.
    #
    # The timer runs *packager* with `run`, *arguments*, the workflow and the
    # project path. *schedule* is a systemd calendar expression. Raises `Error`
    # when it is invalid, or instead of replacing a unit file that Packager did
    # not install or that was changed since.
    def self.install(project : String, workflow : String, schedule : String, packager : String, arguments : Array(String)) : String
      root = File.realpath(project)
      raise Error.new("the project path is not valid UTF-8: #{root.inspect}") unless root.valid_encoding?
      validate_schedule!(schedule)
      name = unit_name(root, workflow)
      timer = File.join(directory, "#{name}.timer")
      service = File.join(directory, "#{name}.service")
      reject_changed!(timer, service)

      command = [executable(packager), "run"] + arguments + [workflow, root]
      contents = {
        service => unit(workflow, root, schedule, service_body(workflow, root, command)),
        timer   => unit(workflow, root, schedule, timer_body(workflow, root, schedule)),
      }
      previous = contents.keys.to_h { |path| {path, File.exists?(path) ? File.read(path) : nil} }
      enabled = !previous[timer].nil? && systemctl?("is-enabled", "#{name}.timer")
      active = !previous[timer].nil? && systemctl?("is-active", "#{name}.timer")
      begin
        Dir.mkdir_p(directory)
        contents.each { |path, content| File.write(path, content) }
        systemctl("daemon-reload")
        systemctl("enable", "#{name}.timer")
        # Starting an active timer would keep its old schedule.
        systemctl("stop", "#{name}.timer")
        forget_last_run(name)
        systemctl("start", "#{name}.timer")
      rescue ex : Error | IO::Error
        restore(name, previous, enabled, active)
        raise ex
      end
      timer
    end

    # Stops the timer of *workflow* in *project*, removes its unit files and returns their paths.
    #
    # The project may no longer exist. Raises `Error` when there is no timer,
    # or when a unit file was not installed by Packager or was changed since.
    # Reports to *stderr* when systemd could not reload its units afterwards.
    def self.uninstall(project : String, workflow : String, stderr : IO = STDERR) : Array(String)
      root = resolve(project)
      name = unit_name(root, workflow)
      timer = File.join(directory, "#{name}.timer")
      service = File.join(directory, "#{name}.service")
      reject_changed!(timer, service)
      installed = [timer, service].reject { |path| origin(path).missing? }
      raise Error.new("there is no timer for the workflow #{workflow} in #{root}") if installed.empty?
      if installed.includes?(timer)
        systemctl("disable", "--now", "#{name}.timer")
      else
        # systemd may still know a timer whose file was removed by hand.
        systemctl?("stop", "#{name}.timer")
        systemctl?("disable", "#{name}.timer")
      end
      forget_last_run(name)
      installed.each { |path| File.delete(path) }
      begin
        systemctl("daemon-reload")
      rescue ex : Error
        # The files are gone, so running the command again could not repeat this.
        stderr.puts("packager: #{ex.message}; run systemctl --user daemon-reload")
      end
      # Otherwise a failed run would show up on the next timer of this name.
      systemctl?("reset-failed", "#{name}.service")
      installed
    end

    # Returns the installed timers of all projects, sorted by project and workflow.
    def self.list : Array(Entry)
      return [] of Entry unless Dir.exists?(directory)
      entries = Dir.children(directory).compact_map do |file|
        next unless file.starts_with?("packager-") && file.ends_with?(".timer")
        next unless unit = read(File.join(directory, file))
        metadata, unchanged = unit
        service = file.rchop(".timer") + ".service"
        unchanged &&= origin(File.join(directory, service)).packager?
        next_run = properties(file, "NextElapseUSecRealtime")["NextElapseUSecRealtime"]?.presence
        Entry.new(file, metadata.workflow, metadata.project, metadata.schedule, next_run, last_run(service), !unchanged)
      end
      entries.sort_by! { |entry| {entry.project, entry.workflow} }
    end

    private def self.directory : String
      # The XDG specification ignores relative paths.
      config = ENV["XDG_CONFIG_HOME"]?.presence.try { |path| path if path.starts_with?('/') }
      File.join(config || Path.home.join(".config").to_s, "systemd", "user")
    end

    # Returns the real path of *path*, whose last components may be missing.
    private def self.resolve(path : String, links : Int32 = 0) : String
      return File.realpath(path) if File.exists?(path)
      raise Error.new("too many symbolic links in #{path}") if links > 40
      path = File.expand_path(path)
      parent = resolve(File.dirname(path), links + 1)
      path = File.join(parent, File.basename(path))
      return path unless File.symlink?(path)
      resolve(File.expand_path(File.readlink(path), parent), links + 1)
    end

    private def self.unit_name(root : String, workflow : String) : String
      "packager-#{workflow}-#{Digest::SHA256.hexdigest(root)[0, 12]}"
    end

    private def self.executable(packager : String) : String
      return packager if packager.starts_with?('/')
      File.expand_path(Process.find_executable(packager) || raise Error.new("could not find the executable #{packager}"))
    end

    private def self.validate_schedule!(schedule : String) : Nil
      if schedule.blank? || !schedule.valid_encoding? || schedule.each_char.any?(&.control?)
        raise Error.new("invalid schedule #{schedule.inspect}")
      end
      result = Command.run("systemd-analyze", ["calendar", "--", schedule], env: {"LC_ALL" => "C"})
      unless result.status.success?
        raise Error.new("invalid schedule #{schedule.inspect}: #{result.output.strip.presence || "systemd-analyze failed"}")
      end
      raise Error.new("the schedule #{schedule.inspect} has no future run") if result.output.matches?(/^\s*Next elapse: never\s*$/m)
    end

    private def self.unit(workflow : String, root : String, schedule : String, body : String) : String
      metadata = Metadata.new(workflow, root, schedule, Digest::SHA256.hexdigest(body))
      "#{MARKER}\n# #{metadata.to_json}\n#{body}"
    end

    private def self.service_body(workflow : String, root : String, command : Array(String)) : String
      # The user manager has its own PATH, which often lacks the tools of the shell.
      path = ENV["PATH"]?.presence
      raise Error.new("PATH is not valid UTF-8: #{path.inspect}") unless path.nil? || path.valid_encoding?
      String.build do |body|
        body << "[Unit]\nDescription=" << description(workflow, root) << "\n\n"
        body << "[Service]\nType=oneshot\n"
        body << "Environment=" << quote("PATH=#{path}") << '\n' if path
        # The colon turns off the expansion of `$` in the command.
        body << "ExecStart=" << quote(":#{command.first}")
        command.each(within: 1..) { |argument| body << ' ' << quote(argument) }
        body << '\n'
      end
    end

    private def self.timer_body(workflow : String, root : String, schedule : String) : String
      <<-UNIT
      [Unit]
      Description=#{description(workflow, root)}

      [Timer]
      OnCalendar=#{schedule.gsub('%', "%%")}
      Persistent=true

      [Install]
      WantedBy=timers.target

      UNIT
    end

    private def self.description(workflow : String, root : String) : String
      "Packager workflow #{workflow} in #{root.inspect}".gsub('%', "%%")
    end

    # Quotes *word* for a unit file, where `%` starts a specifier.
    private def self.quote(word : String) : String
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

    # Returns the metadata of a unit file and whether the rest is unchanged,
    # or `nil` when Packager did not write the file.
    private def self.read(path : String) : {Metadata, Bool}?
      return unless File.info?(path, follow_symlinks: false).try(&.file?)
      marker, _, rest = File.read(path).partition('\n')
      return unless marker == MARKER
      line, _, body = rest.partition('\n')
      metadata = Metadata.from_json(line.lchop("# "))
      {metadata, metadata.digest == Digest::SHA256.hexdigest(body)}
    rescue JSON::ParseException
      nil
    end

    private def self.origin(path : String) : Origin
      return Origin::Missing unless File.info?(path, follow_symlinks: false)
      return Origin::Foreign unless unit = read(path)
      unit[1] ? Origin::Packager : Origin::Changed
    end

    private def self.reject_changed!(*paths : String) : Nil
      paths.each do |path|
        case origin(path)
        in .foreign? then raise Error.new("#{path} was not installed by Packager; remove it yourself")
        in .changed? then raise Error.new("#{path} was changed after its installation; remove it yourself")
        in .missing?, .packager?
        end
      end
    end

    # Puts the unit files and the state of the timer back after a failed
    # installation, as far as possible.
    private def self.restore(name : String, previous : Hash(String, String?), enabled : Bool, active : Bool) : Nil
      systemctl?("disable", "--now", "#{name}.timer") unless enabled
      previous.each do |path, content|
        content ? File.write(path, content) : File.delete?(path)
      rescue IO::Error
        # The first failure is the one to report.
      end
      systemctl?("daemon-reload")
      systemctl?("restart", "#{name}.timer") if active
    end

    private def self.last_run(service : String) : LastRun
      values = properties(service, "ActiveState", "Result", "ExecMainStatus", "ExecMainExitTimestamp")
      return LastRun::Running if values["ActiveState"]? == "activating"
      # A run that could not be started has no exit time.
      return LastRun::Failed if values["ActiveState"]? == "failed"
      return LastRun::Unknown unless values["ExecMainExitTimestamp"]?.presence
      # `systemctl reset-failed` resets the result but not the exit status.
      values["Result"]? == "success" && values["ExecMainStatus"]? == "0" ? LastRun::Passed : LastRun::Failed
    end

    private def self.properties(unit : String, *names : String) : Hash(String, String)
      output = systemctl("show", "--property=#{names.join(',')}", unit)
      output.each_line.to_h do |line|
        name, _, value = line.partition('=')
        {name, value}
      end
    end

    # Removes the time of the last run that systemd keeps for a stopped timer.
    # With it, a new timer would catch up a run that its schedule never missed.
    private def self.forget_last_run(name : String) : Nil
      systemctl?("clean", "--what=state", "#{name}.timer")
    end

    private def self.systemctl(*arguments : String) : String
      Command.run!("systemctl", ["--user"] + arguments.to_a, env: {"LC_ALL" => "C"})
    end

    private def self.systemctl?(*arguments : String) : Bool
      systemctl(*arguments)
      true
    rescue Error
      false
    end
  end
end
