require "./spec_helper"

private SYSTEMCTL = <<-'SH'
  #!/bin/sh
  root=${0%/*/*}
  printf '%s\n' "$*" >> "$root/systemctl.log"
  if [ "$2" = show ]; then
    cat "$root/show"
  elif [ -f "$root/fail" ] && [ "$2" = "$(cat "$root/fail")" ]; then
    echo refused >&2
    exit 1
  fi
  SH

private SYSTEMD_ANALYZE = <<-'SH'
  #!/bin/sh
  case "$3" in
    nonsense) echo "Failed to parse calendar specification" >&2; exit 1 ;;
    2020-01-01) echo "    Next elapse: never" ;;
    *) echo "    Next elapse: Fri 2027-01-01 00:00:00 UTC" ;;
  esac
  SH

# A project and the environment of a user whose systemd is fake.
private class TimerProject
  getter root : String
  getter path : String

  def initialize(@root : String, name = "demo")
    @path = File.join(File.realpath(@root), name)
    Dir.mkdir_p(@path)
    create_workflow_project(@path, %(test: {steps: [{run: ["true"]}]}\nother: {steps: [{run: ["true"]}]}))
    bin = File.join(@root, "fake-bin")
    Dir.mkdir_p(bin)
    {"systemctl" => SYSTEMCTL, "systemd-analyze" => SYSTEMD_ANALYZE}.each do |program, script|
      File.write(File.join(bin, program), script + "\n")
      File.chmod(File.join(bin, program), 0o755)
    end
    File.write(File.join(@root, "show"), "")
    @environment = {
      "PATH"              => "#{bin}:#{ENV["PATH"]}",
      "XDG_CONFIG_HOME"   => File.join(@root, "config"),
      "GIT_CONFIG_GLOBAL" => "/dev/null",
      "GIT_CONFIG_SYSTEM" => "/dev/null",
      "GITHUB_ACTIONS"    => "false",
    }
  end

  def cli(*arguments : String) : {Int32, String, String}
    cli(arguments.to_a)
  end

  def cli(arguments : Array(String)) : {Int32, String, String}
    output = IO::Memory.new
    errors = IO::Memory.new
    status = 0
    with_environment(@environment) do
      status = Packager::CLI.new(arguments.dup, output, errors, IO::Memory.new, "/opt/packager").run
    end
    {status, output.to_s, errors.to_s}
  end

  def install(*arguments : String) : Nil
    status, _, errors = cli("timer", "install", "test", path, *arguments)
    errors.should eq("")
    status.should eq(0)
  end

  # Returns the paths of the installed unit files with the suffix *type*.
  def units(type = "") : Array(String)
    Dir.glob(File.join(root, "config/systemd/user/*#{type}")).sort!
  end

  # Returns the systemctl calls since the last time.
  def calls : Array(String)
    log = File.join(root, "systemctl.log")
    lines = File.exists?(log) ? File.read_lines(log) : [] of String
    File.delete?(log)
    lines
  end
end

private def with_timers(name = "demo", & : TimerProject ->) : Nil
  with_project { |root| yield TimerProject.new(root, name) }
end

describe "timers" do
  it "installs and starts a timer" do
    with_timers do |project|
      status, output, _ = project.cli("timer", "install", "test", project.path, "--schedule", "Mon..Fri 09:00", "--jobs", "2")
      status.should eq(0)
      timer = project.units(".timer").first
      unit = File.basename(timer)
      unit.should match(/\Apackager-test-[0-9a-f]{12}\.timer\z/)
      output.should contain("installed #{timer}\n")
      File.read(timer).should contain("\nOnCalendar=Mon..Fri 09:00\nPersistent=true\n")
      service = File.read(project.units(".service").first)
      service.should contain(%(\nExecStart=":/opt/packager" "run" "--jobs" "2" "test" "#{project.path}"\n))
      service.should contain(%(\nEnvironment="PATH=#{project.root}/fake-bin:))
      project.calls.should eq(["--user daemon-reload", "--user enable #{unit}", "--user stop #{unit}", "--user clean --what=state #{unit}", "--user start #{unit}"])
    end
  end

  it "quotes special characters for systemd" do
    with_timers(%(a "b" \\ $HOME %h)) do |project|
      project.install("--schedule", "daily")
      service = File.read(project.units(".service").first)
      service.should contain(%q(/a \"b\" \\ $HOME %%h") + "\n")
      project.cli("timer", "list")[1].should contain("test in #{project.path}\n")
    end
  end

  it "stores a manifest path that does not depend on the working directory" do
    with_timers do |project|
      File.rename(File.join(project.path, "packager.yml"), File.join(project.path, "other.yml"))
      project.install("--schedule", "daily", "--config", "other.yml")
      File.read(project.units(".service").first).should contain(%("--config" "#{project.path}/other.yml" "test"))
    end
  end

  it "keeps the revision for later checkouts" do
    with_timers do |project|
      [["init", "--quiet"], ["add", "--all"], ["-c", "user.name=Spec", "-c", "user.email=spec@example.invalid", "commit", "--quiet", "--message", "snapshot"]].each do |arguments|
        Process.run("git", arguments, chdir: project.path, env: {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"}).success?.should be_true
      end
      project.install("--schedule", "daily", "--clean", "--config", "packager.yml")
      File.read(project.units(".service").first).should contain(%("run" "--revision" "HEAD" "--config" "packager.yml" "test"))
    end
  end

  it "replaces the schedule of an installed timer" do
    with_timers do |project|
      project.install("--schedule", "daily")
      project.install("--schedule", "weekly")
      project.units.size.should eq(2)
      File.read(project.units(".timer").first).should contain("\nOnCalendar=weekly\n")
    end
  end

  it "rejects invalid requests without writing anything" do
    with_timers do |project|
      {
        ["test", project.path]                                     => "timer install requires --schedule",
        ["test", project.path, "--schedule", "nonsense"]           => "invalid schedule \"nonsense\": Failed to parse",
        ["test", project.path, "--schedule", "2020-01-01"]         => "has no future run",
        ["test", project.path, "--schedule", "daily\nOnBootSec=1"] => "invalid schedule",
        ["missing", project.path, "--schedule", "daily"]           => "missing",
        ["test", project.path, "--schedule", "daily", "--status"]  => "--status requires --clean or --revision",
        ["--schedule", "daily"]                                    => "timer install requires a workflow name",
      }.each do |arguments, message|
        status, _, errors = project.cli(["timer", "install"] + arguments)
        status.should eq(1)
        errors.should contain(message)
      end
      project.units.should be_empty
      project.calls.should be_empty
    end
  end

  it "removes the unit files when systemd refuses the timer" do
    with_timers do |project|
      File.write(File.join(project.root, "fail"), "start")
      status, _, errors = project.cli("timer", "install", "test", project.path, "--schedule", "daily")
      status.should eq(1)
      errors.should contain("refused")
      project.units.should be_empty
      project.calls.last(2).map(&.split[1]).should eq(["disable", "daemon-reload"])
    end
  end

  it "keeps the previous timer when systemd refuses its replacement" do
    with_timers do |project|
      project.install("--schedule", "daily")
      before = project.units.map { |path| File.read(path) }
      File.write(File.join(project.root, "fail"), "enable")
      project.cli("timer", "install", "test", project.path, "--schedule", "weekly")[0].should eq(1)
      project.units.map { |path| File.read(path) }.should eq(before)
      project.calls.last.should contain("restart")
    end
  end

  it "neither replaces nor removes unit files that were changed" do
    [".timer", ".service"].each do |type|
      with_timers do |project|
        project.install("--schedule", "daily")
        path = project.units(type).first
        File.write(path, File.read(path) + "# mine\n")
        project.calls
        [["install", "test", project.path, "--schedule", "weekly"], ["uninstall", "test", project.path]].each do |arguments|
          status, _, errors = project.cli(["timer"] + arguments)
          status.should eq(1)
          errors.should contain("#{path} was changed after its installation")
        end
        File.read(path).should end_with("# mine\n")
        project.units.size.should eq(2)
        project.calls.should be_empty
      end
    end
  end

  it "keeps unit files of others" do
    with_timers do |project|
      project.install("--schedule", "daily")
      path = project.units(".timer").first
      File.write(path, "[Timer]\nOnCalendar=daily\n")
      project.cli("timer", "uninstall", "test", project.path)[2].should contain("was not installed by Packager")
      project.cli("timer", "list")[1].should eq("no timers are installed\n")
      File.exists?(path).should be_true
    end
  end

  it "uninstalls only the timer of the workflow, also without the project" do
    with_timers do |project|
      project.install("--schedule", "daily")
      project.cli("timer", "install", "other", project.path, "--schedule", "daily")[0].should eq(0)
      project.calls
      FileUtils.rm_rf(project.path)
      status, output, _ = project.cli("timer", "uninstall", "test", project.path)
      status.should eq(0)
      output.lines.size.should eq(2)
      project.units.map { |path| File.basename(path).split('-')[1] }.should eq(["other", "other"])
      project.calls.map { |call| call.split[1] }.should eq(["disable", "clean", "daemon-reload"])
      project.cli("timer", "uninstall", "test", project.path)[2].should contain("there is no timer for the workflow test")
    end
  end

  it "lists the timers with their runs" do
    with_timers do |project|
      project.cli("timer", "list")[1].should eq("no timers are installed\n")
      project.install("--schedule", "daily")
      {
        "NextElapseUSecRealtime=Fri 2027-01-01 00:00:00 UTC\nActiveState=inactive\nResult=success\nExecMainExitTimestamp=\n" => {"Fri 2027-01-01 00:00:00 UTC", "unknown"},
        "NextElapseUSecRealtime=\nActiveState=activating\nResult=success\nExecMainExitTimestamp=\n"                          => {"none", "running"},
        "NextElapseUSecRealtime=\nActiveState=inactive\nResult=success\nExecMainExitTimestamp=Thu 2026-12-24 00:00:00 UTC\n" => {"none", "passed"},
        "NextElapseUSecRealtime=\nActiveState=failed\nResult=exit-code\nExecMainExitTimestamp=Thu 2026-12-24 00:00:00 UTC\n" => {"none", "failed"},
      }.each do |properties, (next_run, last_run)|
        File.write(File.join(project.root, "show"), properties)
        project.cli("timer", "list")[1].should eq(<<-TEXT)
          test in #{project.path}
            schedule  daily
            next run  #{next_run}
            last run  #{last_run}
            unit      #{File.basename(project.units(".timer").first)}

          TEXT
      end
    end
  end
end
