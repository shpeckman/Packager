require "./spec_helper"

private SYSTEMCTL = <<-'SH'
  #!/bin/sh
  root=${0%/*/*}
  [ "$LC_ALL" = C ] || { echo "translated output" >&2; exit 1; }
  printf '%s\n' "$*" >> "$root/systemctl.log"
  if [ "$2" = show ]; then
    for name in $(echo "${3#--property=}" | tr , ' '); do
      grep "^$name=" "$root/show.${4##*.}"
    done
    exit 0
  elif [ -f "$root/fail" ] && grep -qx -e "$2" "$root/fail"; then
    echo refused >&2
    exit 1
  fi
  SH

private SYSTEMD_ANALYZE = <<-'SH'
  #!/bin/sh
  [ "$LC_ALL" = C ] || { echo "translated output" >&2; exit 1; }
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
    {"systemctl" => SYSTEMCTL, "systemd-analyze" => SYSTEMD_ANALYZE, "gh" => "#!/bin/sh"}.each do |program, script|
      File.write(File.join(bin, program), script + "\n")
      File.chmod(File.join(bin, program), 0o755)
    end
    show("", "")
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

  # Runs the CLI with *directory* added to the end of `PATH`.
  def cli(arguments : Array(String), directory : String? = nil) : {Int32, String, String}
    output = IO::Memory.new
    errors = IO::Memory.new
    status = 0
    environment = @environment
    environment = environment.merge({"PATH" => "#{environment["PATH"]}:#{directory}"}) if directory
    with_environment(environment) do
      status = Packager::CLI.new(arguments.dup, output, errors, IO::Memory.new, "/opt/packager").run
    end
    {status, output.to_s, errors.to_s}
  end

  def install(*arguments : String) : Nil
    status, _, errors = cli("timer", "install", "test", path, *arguments)
    errors.should eq("")
    status.should eq(0)
  end

  # Sets the properties that systemd reports for every timer and service.
  def show(timer : String, service : String) : Nil
    File.write(File.join(root, "show.timer"), timer)
    File.write(File.join(root, "show.service"), service)
  end

  # Makes the given systemctl commands fail.
  def refuse(*commands : String) : Nil
    File.write(File.join(root, "fail"), commands.join('\n') + '\n')
  end

  def commit : Nil
    identity = ["-c", "user.name=Spec", "-c", "user.email=spec@example.invalid"]
    [["init", "--quiet"], ["add", "--all"], identity + ["commit", "--quiet", "--message", "snapshot"], ["remote", "add", "origin", "git@github.com:acme/demo.git"]].each do |arguments|
      Process.run("git", arguments, chdir: path, env: {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"}).success?.should be_true
    end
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
      service.should contain(%(\nExecStart=":/opt/packager" "run" "--no-user-config" "--jobs" "2" "test" "#{project.path}"\n))
      service.should contain(%(\nEnvironment="PATH=#{project.root}/fake-bin:))
      project.calls.should eq(["--user daemon-reload", "--user enable #{unit}", "--user stop #{unit}", "--user clean --what=state #{unit}", "--user start #{unit}"])
    end
  end

  it "quotes special characters for systemd" do
    with_timers(%(a "b" \\ $HOME %h)) do |project|
      project.install("--schedule", "daily")
      service = File.read(project.units(".service").first)
      service.should contain(%(\nExecStart=":/opt/packager" "run" "--no-user-config" "test" "#{File.dirname(project.path)}) + %q(/a \"b\" \\ $HOME %%h") + "\n")
      project.cli("timer", "list")[1].should contain("test in #{project.path}\n")
    end
    with_timers("line\nbreak") do |project|
      project.install("--schedule", "%h")
      File.read(project.units(".service").first).should contain(%q(/line\x0abreak") + "\n")
      File.read(project.units(".timer").first).should contain("\nOnCalendar=%%h\n")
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
      project.commit
      project.install("--schedule", "daily", "--clean", "--config", "packager.yml")
      File.read(project.units(".service").first).should contain(%("run" "--no-user-config" "--revision" "HEAD" "--config" "packager.yml" "test"))
      project.install("--schedule", "daily", "--clean", "--status")
      File.read(project.units(".service").first).lines.find!(&.starts_with?("ExecStart=")).should contain(%("--status"))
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
        ["test", "--schedule", "daily", "--schedule", "weekly"]    => "accepts --schedule only once",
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
      project.refuse("start")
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
      unit = File.basename(project.units(".timer").first)
      project.refuse("enable")
      project.cli("timer", "install", "test", project.path, "--schedule", "weekly")[0].should eq(1)
      project.units.map { |path| File.read(path) }.should eq(before)
      calls = project.calls
      calls.last.should eq("--user restart #{unit}")
      calls.none?(&.includes?("disable")).should be_true
    end
  end

  it "leaves a disabled timer disabled when systemd refuses its replacement" do
    with_timers do |project|
      project.install("--schedule", "daily")
      unit = File.basename(project.units(".timer").first)
      project.refuse("is-enabled", "is-active", "start")
      project.calls
      project.cli("timer", "install", "test", project.path, "--schedule", "weekly")[0].should eq(1)
      calls = project.calls
      calls.last(2).should eq(["--user disable --now #{unit}", "--user daemon-reload"])
      File.read(project.units(".timer").first).should contain("OnCalendar=daily")
    end
  end

  it "enables nothing when a timer without its .timer file cannot be repaired" do
    with_timers do |project|
      project.install("--schedule", "daily")
      unit = File.basename(project.units(".timer").first)
      File.delete(project.units(".timer").first)
      project.refuse("start")
      project.calls
      project.cli("timer", "install", "test", project.path, "--schedule", "daily")[0].should eq(1)
      project.calls.last(2).should eq(["--user disable --now #{unit}", "--user daemon-reload"])
      project.units.map { |path| File.extname(path) }.should eq([".service"])
    end
  end

  it "refuses a PATH that a unit file cannot hold" do
    with_timers do |project|
      status, _, errors = project.cli(["timer", "install", "test", project.path, "--schedule", "daily"], String.new(Bytes[0x2f, 0xff]))
      status.should eq(1)
      errors.should contain("PATH is not valid UTF-8")
      project.units.should be_empty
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
      project.calls.map { |call| call.split[1] }.should eq(["disable", "clean", "daemon-reload", "reset-failed"])
      project.cli("timer", "uninstall", "test", project.path)[2].should contain("there is no timer for the workflow test")
    end
  end

  it "uninstalls the timer of a missing project that is named through a symbolic link" do
    with_timers do |project|
      File.symlink(File.dirname(project.path), File.join(project.root, "parent"))
      File.symlink("demo", File.join(project.root, "direct"))
      ["parent/demo", "direct"].each do |name|
        Dir.mkdir_p(project.path)
        create_workflow_project(project.path, %(test: {steps: [{run: ["true"]}]}))
        project.install("--schedule", "daily")
        FileUtils.rm_rf(project.path)
        status, _, errors = project.cli("timer", "uninstall", "test", File.join(project.root, name))
        errors.should eq("")
        status.should eq(0)
        project.units.should be_empty
      end
    end
  end

  it "finishes an uninstallation whose reload fails" do
    with_timers do |project|
      project.install("--schedule", "daily")
      project.refuse("daemon-reload")
      status, output, errors = project.cli("timer", "uninstall", "test", project.path)
      status.should eq(0)
      output.lines.size.should eq(2)
      errors.should contain("run systemctl --user daemon-reload")
      project.units.should be_empty
    end
  end

  it "disables a timer whose .timer file was removed" do
    with_timers do |project|
      project.install("--schedule", "daily")
      unit = File.basename(project.units(".timer").first)
      File.delete(project.units(".timer").first)
      # systemd does not know the unit any more.
      project.refuse("stop", "disable")
      project.calls
      project.cli("timer", "uninstall", "test", project.path)[0].should eq(0)
      project.calls.first(2).should eq(["--user stop #{unit}", "--user disable #{unit}"])
      project.units.should be_empty
    end
  end

  it "points out changed timers and missing projects" do
    with_timers do |project|
      project.install("--schedule", "daily")
      project.cli("timer", "list")[1].should_not contain("note")
      path = project.units(".timer").first
      File.write(path, File.read(path).sub("OnCalendar=daily", "OnCalendar=hourly"))
      FileUtils.rm_rf(project.path)
      output = project.cli("timer", "list")[1]
      output.should contain("  note      a unit file was changed or removed after the installation")
      output.should contain("  note      the project directory no longer exists")
    end
  end

  it "lists the timers with their runs" do
    with_timers do |project|
      project.cli("timer", "list")[1].should eq("no timers are installed\n")
      project.cli("timer", "list", "--json")[1].should eq("[]\n")
      project.install("--schedule", "daily")
      {
        {"Fri 2027-01-01 00:00:00 UTC", "inactive", "success", "0", ""} => {"Fri 2027-01-01 00:00:00 UTC", "unknown"},
        {"", "activating", "success", "0", ""}                          => {"known after the current run", "running"},
        {"", "inactive", "success", "0", "Thu 2026-12-24 00:00:00 UTC"} => {"none", "passed"},
        {"", "failed", "exit-code", "1", "Thu 2026-12-24 00:00:00 UTC"} => {"none", "failed"},
        {"", "failed", "resources", "0", ""}                            => {"none", "failed"},
        {"", "inactive", "success", "1", "Thu 2026-12-24 00:00:00 UTC"} => {"none", "failed"},
      }.each do |(planned, state, result, code, exited), (next_run, last_run)|
        project.show("NextElapseUSecRealtime=#{planned}\n", "ActiveState=#{state}\nResult=#{result}\nExecMainStatus=#{code}\nExecMainExitTimestamp=#{exited}\n")
        project.cli("timer", "list")[1].should eq(<<-TEXT)
          test in #{project.path}
            schedule  daily
            next run  #{next_run}
            last run  #{last_run}
            unit      #{File.basename(project.units(".timer").first)}

          TEXT

        timer = JSON.parse(project.cli("timer", "list", "--json")[1])[0]
        timer["workflow"].should eq("test")
        timer["project"].should eq(project.path)
        timer["schedule"].should eq("daily")
        timer["last_run"].should eq(last_run)
        timer["missing"].should eq(false)
      end
    end
  end
end

describe "timer with a user configuration" do
  it "keeps the settings of its installation" do
    with_project do |root|
      project = TimerProject.new(root)
      config = File.join(root, "config/packager/config.yml")
      Dir.mkdir_p(File.dirname(config))
      File.write(config, "run: {jobs: 4, container: example.invalid/image}\n")
      units = File.join(root, "config/systemd/user/*.service")

      project.cli("timer", "install", "test", project.path, "--schedule", "daily")[0].should eq 0
      unit = File.read(Dir.glob(units).first)
      unit.should contain "--no-user-config"
      unit.should match /--jobs\W+4/
      unit.should_not contain "--container"

      project.cli("timer", "install", "test", project.path, "--schedule", "daily", "--jobs", "1")[0].should eq 0
      unit = File.read(Dir.glob(units).first)
      unit.should contain "--no-user-config"
      unit.should_not contain "--jobs"
    end
  end
end
