require "json"
require "../system/command"
require "../system/systemd"
require "../error"

module Packager
  # The systemd user timers that run workflows on a schedule.
  module Timer
    MARKER = "# Installed by `packager timer install`; running it again replaces this file."

    private PREFIX = "packager-"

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

    private record Metadata, workflow : String, project : String, schedule : String, digest : String do
      include JSON::Serializable
    end

    private FORMAT = Systemd::UnitFormat(Metadata).new(MARKER)

    # Installs and starts the timer of *workflow* in *project* and returns the path of its unit file.
    #
    # The timer runs *packager* with `run`, *arguments*, the workflow and the
    # project path. *schedule* is a systemd calendar expression. Raises `Error`
    # when it is invalid, or instead of replacing a unit file that Packager did
    # not install or that was changed since.
    def self.install(project : String, workflow : String, schedule : String, packager : String, arguments : Array(String)) : String
      root = Systemd.root(project)
      validate_schedule!(schedule)
      name = Systemd.unit_name(PREFIX, root, workflow)
      timer = Systemd.path("#{name}.timer")
      service = Systemd.path("#{name}.service")
      FORMAT.reject_changed!(timer, service)

      command = [Systemd.executable(packager), "run"] + arguments + [workflow, root]
      contents = {
        service => service_body(workflow, root, command),
        timer   => timer_body(workflow, root, schedule),
      }.transform_values do |body|
        FORMAT.render(body) { |digest| Metadata.new(workflow, root, schedule, digest) }
      end
      Systemd.install("#{name}.timer", contents) do
        # Starting an active timer would keep its old schedule.
        Systemd.systemctl("stop", "#{name}.timer")
        forget_last_run(name)
        Systemd.systemctl("start", "#{name}.timer")
      end
      timer
    end

    # Stops the timer of *workflow* in *project*, removes its unit files and returns their paths.
    #
    # The project may no longer exist. Raises `Error` when there is no timer,
    # or when a unit file was not installed by Packager or was changed since.
    # Reports to *stderr* when systemd could not reload its units afterwards.
    def self.uninstall(project : String, workflow : String, stderr : IO = STDERR) : Array(String)
      root = Systemd.resolve(project)
      name = Systemd.unit_name(PREFIX, root, workflow)
      timer = Systemd.path("#{name}.timer")
      service = Systemd.path("#{name}.service")
      FORMAT.reject_changed!(timer, service)
      installed = [timer, service].reject { |path| FORMAT.origin(path).missing? }
      raise Error.new("there is no timer for the workflow #{workflow} in #{root}") if installed.empty?
      Systemd.uninstall("#{name}.timer", installed, stderr) { forget_last_run(name) }
      installed
    end

    # Returns the installed timers of all projects, sorted by project and workflow.
    def self.list : Array(Entry)
      entries = Systemd.units(PREFIX, ".timer").compact_map do |file|
        next unless unit = FORMAT.read(Systemd.path(file))
        metadata, unchanged = unit
        service = file.rchop(".timer") + ".service"
        unchanged &&= FORMAT.origin(Systemd.path(service)).packager?
        next_run = Systemd.properties(file, "NextElapseUSecRealtime")["NextElapseUSecRealtime"]?.presence
        Entry.new(file, metadata.workflow, metadata.project, metadata.schedule, next_run, last_run(service), !unchanged)
      end
      entries.sort_by! { |entry| {entry.project, entry.workflow} }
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

    private def self.service_body(workflow : String, root : String, command : Array(String)) : String
      <<-UNIT
      [Unit]
      Description=#{description(workflow, root)}

      [Service]
      Type=oneshot
      #{Systemd.command_settings(command)}
      UNIT
    end

    private def self.timer_body(workflow : String, root : String, schedule : String) : String
      <<-UNIT
      [Unit]
      Description=#{description(workflow, root)}

      [Timer]
      OnCalendar=#{Systemd.escape(schedule)}
      Persistent=true

      [Install]
      WantedBy=timers.target

      UNIT
    end

    private def self.description(workflow : String, root : String) : String
      Systemd.escape("Packager workflow #{workflow} in #{root.inspect}")
    end

    private def self.last_run(service : String) : LastRun
      values = Systemd.properties(service, "ActiveState", "Result", "ExecMainStatus", "ExecMainExitTimestamp")
      return LastRun::Running if values["ActiveState"]? == "activating"
      # A run that could not be started has no exit time.
      return LastRun::Failed if values["ActiveState"]? == "failed"
      return LastRun::Unknown unless values["ExecMainExitTimestamp"]?.presence
      # `systemctl reset-failed` resets the result but not the exit status.
      values["Result"]? == "success" && values["ExecMainStatus"]? == "0" ? LastRun::Passed : LastRun::Failed
    end

    # Removes the time of the last run that systemd keeps for a stopped timer.
    # With it, a new timer would catch up a run that its schedule never missed.
    private def self.forget_last_run(name : String) : Nil
      Systemd.systemctl?("clean", "--what=state", "#{name}.timer")
    end
  end
end
