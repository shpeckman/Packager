require "json"
require "../git/git"
require "../git/remote_branches"
require "../system/systemd"
require "../error"
require "./runner_state"

module Packager
  # The systemd user services that keep a `Runner` going.
  module RunnerService
    MARKER = "# Installed by `packager runner install`; running it again replaces this file."

    # Timers are called `packager-NAME`, so no workflow name can lead to the same unit.
    private PREFIX = "packager_runner-"

    # An installed runner with the last run for each of its *branches* that had one.
    #
    # *changed* tells that the unit file was edited after the installation, so
    # that *remote* and *branches* may be outdated.
    record Entry,
      unit : String,
      workflow : String,
      project : String,
      remote : String,
      branches : Array(String),
      active : Bool,
      runs : Hash(String, RunnerState::Run),
      changed : Bool

    private record Metadata, workflow : String, project : String, remote : String, branches : Array(String), digest : String do
      include JSON::Serializable
    end

    private FORMAT = Systemd::UnitFormat(Metadata).new(MARKER)

    # Returns the name of the service for *workflow* in *project*, without its suffix.
    #
    # It is also the owner of the fetched commits and the name of the state file.
    def self.unit_name(project : String, workflow : String) : String
      Systemd.unit_name(PREFIX, Systemd.resolve(project), workflow)
    end

    # Installs and starts the runner of *workflow* in *project* and returns the path of its unit file.
    #
    # The service runs *packager* with `runner watch`, *arguments*, the
    # workflow and the project path. Raises `Error` instead of replacing a unit
    # file that Packager did not install or that was changed since.
    def self.install(project : String, workflow : String, remote : String, branches : Array(String), packager : String, arguments : Array(String)) : String
      root = Systemd.root(project)
      unit = "#{unit_name(root, workflow)}.service"
      path = Systemd.path(unit)
      FORMAT.reject_changed!(path)
      command = [Systemd.executable(packager), "runner", "watch"] + arguments + [workflow, root]
      content = FORMAT.render(body(workflow, root, command)) do |digest|
        Metadata.new(workflow, root, remote, branches, digest)
      end
      # Starting an active service would keep its old options.
      Systemd.install(unit, {path => content}) { Systemd.systemctl("restart", unit) }
      path
    end

    # Stops the runner of *workflow* in *project*, removes its unit file, state
    # and fetched commits, and returns the path of the unit file.
    #
    # The project may no longer exist. Raises `Error` when there is no runner,
    # or when the unit file was not installed by Packager or was changed since.
    # Reports to *stderr* when systemd could not reload its units afterwards.
    def self.uninstall(project : String, workflow : String, stderr : IO = STDERR) : String
      root = Systemd.resolve(project)
      name = unit_name(root, workflow)
      path = Systemd.path("#{name}.service")
      FORMAT.reject_changed!(path)
      raise Error.new("there is no runner for the workflow #{workflow} in #{root}") if FORMAT.origin(path).missing?
      Systemd.uninstall("#{name}.service", [path], stderr) do
        File.delete?(RunnerState.path(name))
        forget_commits(root, name)
      end
      path
    end

    # Returns the installed runners of all projects, sorted by project and workflow.
    def self.list : Array(Entry)
      entries = Systemd.units(PREFIX, ".service").compact_map do |file|
        next unless unit = FORMAT.read(Systemd.path(file))
        metadata, unchanged = unit
        active = Systemd.properties(file, "ActiveState")["ActiveState"]? == "active"
        runs = RunnerState.load(RunnerState.path(file.rchop(".service"))).runs.select(metadata.branches)
        Entry.new(file, metadata.workflow, metadata.project, metadata.remote, metadata.branches, active, runs, !unchanged)
      end
      entries.sort_by! { |entry| {entry.project, entry.workflow} }
    end

    private def self.forget_commits(root : String, name : String) : Nil
      top, _ = Git.locate(root)
      RemoteBranches.forget(top, name)
    rescue Error
      # The repository is gone, and the commits with it.
    end

    private def self.body(workflow : String, root : String, command : Array(String)) : String
      # Packager stops its steps itself, so only it gets the first signal.
      <<-UNIT
      [Unit]
      Description=#{Systemd.escape("Packager runner for #{workflow} in #{root.inspect}")}

      [Service]
      Type=exec
      #{Systemd.command_settings(command)}Restart=always
      RestartSec=30
      KillMode=mixed
      SuccessExitStatus=143

      [Install]
      WantedBy=default.target

      UNIT
    end
  end
end
