require "./spec_helper"

private SYSTEMCTL = <<-'SH'
  if [ "$2" = show ]; then
    grep "^ActiveState=" "$0.show"
  elif [ -f "$0.fail" ] && grep -qx -e "$2" "$0.fail"; then
    echo refused >&2
    exit 1
  fi
  SH

# A project whose remote is a bare repository on this machine that pushes to
# GitHub, and the environment of a user whose systemd and gh are fake.
private class RunnerProject
  getter root : String
  getter path : String
  getter remote : String
  getter environment : Hash(String, String)

  # The first commit, which is on `main` of the remote.
  getter commit : String

  def initialize(root : String)
    @root = File.realpath(root)
    @path = File.join(@root, "demo")
    @remote = File.join(@root, "remote.git")
    Dir.mkdir_p(@path)
    create_workflow_project(@path, %(test: {steps: [{run: ["true"]}]}\nother: {steps: [{run: ["true"]}]}))
    git(@root, "init", "--bare", "--quiet", "--initial-branch=main", @remote)
    git(@path, "init", "--quiet", "--initial-branch=main")
    @commit = commit_all(@path)
    git(@path, "remote", "add", "origin", @remote)
    git(@path, "push", "--quiet", "origin", "main")
    git(@path, "fetch", "--quiet", "origin")
    git(@path, "remote", "set-url", "--push", "origin", "git@github.com:acme/demo.git")
    @environment = fake_command(@root, "systemctl", SYSTEMCTL).merge(gh).merge({
      "XDG_CONFIG_HOME" => File.join(@root, "config"),
      "XDG_STATE_HOME"  => File.join(@root, "state"),
      "XDG_CACHE_HOME"  => File.join(@root, "cache"),
    })
    active("active")
  end

  # Replaces what the fake gh does.
  def gh(body = "exit 0") : Hash(String, String)
    fake_command(root, "gh", body)
  end

  # Sets the state that systemd reports for every service.
  def active(state : String) : Nil
    File.write(File.join(root, "fake-bin/systemctl.show"), "ActiveState=#{state}\n")
  end

  # Makes the given systemctl commands fail.
  def refuse(*commands) : Nil
    File.write(File.join(root, "fake-bin/systemctl.fail"), commands.join('\n') + '\n')
  end

  # Returns the calls of *command* since the last time.
  def calls(command : String) : Array(String)
    log = File.join(root, "#{command}.log")
    lines = File.exists?(log) ? File.read_lines(log) : [] of String
    File.delete?(log)
    lines
  end

  # Pushes a new commit on top of *base* to *branch* from another clone and returns its id.
  def push(message : String, branch = "main", base = "main") : String
    elsewhere = File.join(root, "elsewhere")
    git(root, "clone", "--quiet", remote, elsewhere) unless Dir.exists?(elsewhere)
    git(elsewhere, "fetch", "--quiet", "--prune", "origin")
    git(elsewhere, "checkout", "--quiet", "--detach", base == "main" ? "origin/main" : base)
    git(elsewhere, "commit", "--quiet", "--allow-empty", "--message", message)
    git(elsewhere, "push", "--quiet", "--force", "origin", "HEAD:refs/heads/#{branch}")
    git(elsewhere, "rev-parse", "HEAD")
  end

  def cli(*arguments) : {Int32, String, String}
    output = IO::Memory.new
    errors = IO::Memory.new
    status = 0
    with_environment(environment) do
      status = Packager::CLI.new(arguments.to_a, output, errors, IO::Memory.new, "/opt/packager").run
    end
    {status, output.to_s, errors.to_s}
  end

  def install(*arguments) : Nil
    status, _, errors = cli("runner", "install", "test", path, *arguments)
    errors.should eq("")
    status.should eq(0)
  end

  def unit : String
    Packager::RunnerService.unit_name(path, "test")
  end

  def state_path : String
    File.join(root, "state/packager/runners/#{unit}.json")
  end

  # Returns a runner that starts from the saved state, as after a restart.
  def runner(branches = ["main"], log : IO = IO::Memory.new, status = false, cancellation = Packager::Cancellation.new) : Packager::Runner
    remote = Packager::RemoteBranches.new(path, "origin", unit, cancellation)
    state = Packager::RunnerState.load(state_path)
    Packager::Runner.new("test", remote, branches, state, log, status ? remote.adapter : nil, cancellation)
  end

  # Polls once and returns the tested commits and whether every branch could be looked at.
  def poll(runner : Packager::Runner, failure : String? = nil) : {Array(String), Bool}
    commits = [] of String
    complete = with_environment(environment) do
      runner.poll do |commit|
        commits << commit
        raise Packager::Error.new(failure) if failure
      end
    end
    {commits, complete}
  end

  def units : Array(String)
    Dir.glob(File.join(root, "config/systemd/user/*")).sort!
  end

  def private_refs : Array(String)
    git(path, "for-each-ref", "--format=%(refname)", "refs/packager/").lines
  end
end

private def with_runner(& : RunnerProject ->) : Nil
  with_project { |root| yield RunnerProject.new(root) }
end

describe "runners" do
  describe "polling" do
    it "tests a commit once, also after a restart" do
      with_runner do |project|
        runner = project.runner
        project.poll(runner).should eq({[project.commit], true})
        project.poll(runner).should eq({[] of String, true})
        project.poll(project.runner).should eq({[] of String, true})
        commit = project.push("second")
        project.poll(runner).should eq({[commit], true})
        project.poll(project.runner).should eq({[] of String, true})
      end
    end

    it "tests only the newest of several commits" do
      with_runner do |project|
        project.push("second")
        newest = project.push("third")
        project.poll(project.runner).should eq({[newest], true})
      end
    end

    it "does not test a failed commit again" do
      with_runner do |project|
        log = IO::Memory.new
        runner = project.runner(log: log)
        project.poll(runner, "step 1/1 failed").should eq({[project.commit], true})
        project.poll(runner).should eq({[] of String, true})
        short = project.commit[0, 12]
        log.to_s.should start_with("packager: running test for #{short} on main\npackager: step 1/1 failed\npackager: test failed for #{short} in ")
      end
    end

    it "tests a commit once for all branches" do
      with_runner do |project|
        git(project.root, "--git-dir", project.remote, "branch", "release/1", "main")
        log = IO::Memory.new
        project.poll(project.runner(["main", "release/1"], log), "broken").first.should eq([project.commit])
        log.to_s.should contain("#{project.commit[0, 12]} on release/1 failed before\n")
      end
    end

    it "separates branches whose names contain each other" do
      with_runner do |project|
        fix = project.push("fix", "fix")
        project.poll(project.runner(["fix"])).first.should eq([fix])
        git(project.root, "--git-dir", project.remote, "branch", "-D", "fix")
        nested = project.push("nested", "fix/a")
        similar = project.push("similar", "other/main")
        project.poll(project.runner(["main", "fix/a", "other/main"])).first.should eq([project.commit, nested, similar])
      end
    end

    it "follows a branch that was rewritten" do
      with_runner do |project|
        runner = project.runner
        project.push("second")
        project.poll(runner)
        rewritten = project.push("rewritten", base: project.commit)
        project.poll(runner).should eq({[rewritten], true})
      end
    end

    it "reports a missing branch once and goes on with the others" do
      with_runner do |project|
        log = IO::Memory.new
        runner = project.runner(["gone", "main"], log)
        project.poll(runner).should eq({[project.commit], true})
        project.poll(runner)
        log.to_s.scan("packager: gone: the branch does not exist on origin\n").size.should eq(1)
        commit = project.push("back", "gone")
        project.poll(runner).first.should eq([commit])
      end
    end

    it "tries again after the remote could not be reached" do
      with_runner do |project|
        log = IO::Memory.new
        runner = project.runner(log: log)
        File.rename(project.remote, "#{project.remote}.away")
        2.times { project.poll(runner).should eq({[] of String, false}) }
        log.to_s.lines.count(&.starts_with?("packager: cannot read ")).should eq(1)
        File.rename("#{project.remote}.away", project.remote)
        project.poll(runner).should eq({[project.commit], true})
      end
    end

    it "tests an interrupted commit again" do
      with_runner do |project|
        cancellation = Packager::Cancellation.new
        with_environment(project.environment) do
          expect_raises(Packager::Interrupted) do
            project.runner(cancellation: cancellation).poll do
              cancellation.cancel(Signal::TERM)
              cancellation.check!
            end
          end
        end
        File.exists?(project.state_path).should be_false
        project.poll(project.runner).first.should eq([project.commit])
      end
    end

    it "starts over when the state is damaged" do
      with_runner do |project|
        project.poll(project.runner)
        File.write(project.state_path, "{")
        project.poll(project.runner).first.should eq([project.commit])
      end
    end

    it "leaves branches, remote-tracking branches and the working tree alone" do
      with_runner do |project|
        File.write(File.join(project.path, "README.md"), "edited\n")
        before = {git(project.path, "for-each-ref", "refs/heads", "refs/remotes"), git(project.path, "status", "--porcelain")}
        git(project.root, "--git-dir", project.remote, "tag", "v1")
        project.push("second")
        project.poll(project.runner)
        {git(project.path, "for-each-ref", "refs/heads", "refs/remotes"), git(project.path, "status", "--porcelain")}.should eq(before)
        git(project.path, "tag").should eq("")
        File.exists?(File.join(project.path, ".git/FETCH_HEAD")).should be_false if before[0].empty?
        project.private_refs.should eq(["refs/packager/#{project.unit}/main"])
      end
    end

    it "stops waiting when cancelled" do
      with_runner do |project|
        cancellation = Packager::Cancellation.new
        with_environment(project.environment) do
          expect_raises(Packager::Interrupted) do
            project.runner(cancellation: cancellation).watch(1.hour) do
              spawn { cancellation.cancel(Signal::TERM) }
            end
          end
        end
        Packager::RunnerState.load(project.state_path).runs["main"].commit.should eq(project.commit)
      end
    end
  end

  describe "commit status" do
    it "sets the status of the tested commit where the remote pushes to" do
      with_runner do |project|
        project.poll(project.runner(status: true), "broken")
        calls = project.calls("gh")
        calls.size.should eq(2)
        calls.each(&.should contain("repos/acme/demo/statuses/#{project.commit}"))
        calls[0].should contain("state=pending")
        calls[1].should contain("state=failure")
      end
    end

    it "tests a commit later when its status cannot be set" do
      with_runner do |project|
        project.gh("echo offline >&2; exit 1")
        runner = project.runner(status: true)
        project.poll(runner).should eq({[] of String, false})
        project.gh
        project.poll(runner).should eq({[project.commit], true})
      end
    end

    it "keeps the result when the final status cannot be set" do
      with_runner do |project|
        project.gh(%q{case "$*" in *state=pending*) exit 0 ;; esac; echo offline >&2; exit 1})
        log = IO::Memory.new
        runner = project.runner(log: log, status: true)
        project.poll(runner).should eq({[project.commit], true})
        project.poll(runner).should eq({[] of String, true})
        log.to_s.should contain("offline")
        Packager::RunnerState.load(project.state_path).runs["main"].result.passed?.should be_true
      end
    end
  end

  describe "installation" do
    it "installs and starts a service for the default branch" do
      with_runner do |project|
        status, output, errors = project.cli("runner", "install", "test", project.path)
        errors.should eq("")
        status.should eq(0)
        file = project.units.first
        project.units.size.should eq(1)
        unit = File.basename(file)
        unit.should match(/\Apackager_runner-test-[0-9a-f]{12}\.service\z/)
        output.should eq("installed #{file}\ntest now runs for new commits on main of origin; packager runner list shows the results\n")
        content = File.read(file)
        content.should contain(%(\nExecStart=":/opt/packager" "runner" "watch" "--remote" "origin" "--branch" "main" "test" "#{project.path}"\n))
        content.should contain(%(\nEnvironment="PATH=#{project.root}/fake-bin:))
        content.should contain("\nRestart=always\n")
        content.should contain("\nKillMode=mixed\n")
        project.calls("systemctl").should eq(["--user daemon-reload", "--user enable #{unit}", "--user restart #{unit}"])
      end
    end

    it "gives workflows the stored secrets of the project" do
      with_runner do |project|
        record = File.join(project.root, "record")
        create_workflow_project(project.path, <<-YAML)
          test:
            secrets: [DEMO_TOKEN]
            steps:
              - run: [sh, -c, 'echo "token $DEMO_TOKEN"; printf %s "$DEMO_TOKEN" > "#{record}"']
          YAML
        commit_all(project.path)
        git(project.path, "push", "--quiet", project.remote, "HEAD:refs/heads/main")
        with_environment(project.environment) do
          Packager::SecretStore.new(project.path).set("DEMO_TOKEN", "fake-value")
        end

        output = IO::Memory.new
        errors = IO::Memory.new
        # The runner watches until it is told to stop.
        spawn do
          eventually { errors.to_s.matches?(/test (passed|failed) for/) }
          Process.signal(Signal::TERM, Process.pid)
        end
        with_environment(project.environment) do
          arguments = ["runner", "watch", "--remote", "origin", "--branch", "main", "test", project.path]
          Packager::CLI.new(arguments, output, errors, IO::Memory.new, "/opt/packager").run
        end
        errors.to_s.should contain("test passed for")
        File.read(record).should eq("fake-value")
        output.to_s.should contain("token ***")
        (output.to_s + errors.to_s).should_not contain("fake-value")
      end
    end

    it "passes its options on" do
      with_runner do |project|
        project.push("release", "release/1")
        project.install("--branch", "main", "--branch", "release/1", "--interval", "30", "--jobs", "2", "--status")
        File.read(project.units.first).should contain(%("--branch" "main" "--branch" "release/1" "--interval" "30" "--jobs" "2" "--status" "test"))
      end
    end

    it "replaces an installed runner" do
      with_runner do |project|
        project.install
        project.install("--interval", "90")
        project.units.size.should eq(1)
        File.read(project.units.first).should contain(%("--interval" "90"))
      end
    end

    it "rejects what cannot work" do
      with_runner do |project|
        {
          ["--interval", "5"]       => "--interval must be a whole number of at least 10",
          ["--interval", "soon"]    => "--interval must be a whole number of at least 10",
          ["--branch", "a..b"]      => "invalid branch name",
          ["--branch", "gone"]      => "not on origin: gone",
          ["--remote", "elsewhere"] => "has no remote elsewhere",
        }.each do |options, message|
          status, _, errors = project.cli("runner", "install", "test", project.path, options[0], options[1])
          status.should_not eq(0)
          errors.should contain(message)
        end
        status, _, errors = project.cli("runner", "install", "missing", project.path)
        status.should_not eq(0)
        errors.should contain("missing")
        git(project.path, "remote", "set-url", "--push", "origin", project.remote)
        status, _, errors = project.cli("runner", "install", "test", project.path, "--status")
        status.should_not eq(0)
        errors.should contain("--status requires a remote on GitHub or gitlab.com")
        project.units.should be_empty
      end
    end

    it "restores the previous unit when systemd refuses the new one" do
      with_runner do |project|
        project.install
        before = File.read(project.units.first)
        project.refuse("restart")
        status, _, errors = project.cli("runner", "install", "test", project.path, "--interval", "90")
        status.should_not eq(0)
        errors.should contain("refused")
        File.read(project.units.first).should eq(before)
      end
    end

    it "neither replaces nor removes a changed unit" do
      with_runner do |project|
        project.install
        file = project.units.first
        File.write(file, File.read(file).sub("RestartSec=30", "RestartSec=5"))
        {"install", "uninstall"}.each do |action|
          status, _, errors = project.cli("runner", action, "test", project.path)
          status.should_not eq(0)
          errors.should contain("#{file} was changed after its installation; remove it yourself")
        end
        File.read(file).should contain("RestartSec=5")
        project.cli("runner", "list")[1].should contain("note      the unit file was changed after the installation")
      end
    end

    it "removes the unit, the state and the fetched commits" do
      with_runner do |project|
        project.install
        project.poll(project.runner)
        project.calls("systemctl")
        file = project.units.first
        status, output, errors = project.cli("runner", "uninstall", "test", project.path)
        errors.should eq("")
        status.should eq(0)
        output.should eq("removed #{file}\n")
        project.units.should be_empty
        File.exists?(project.state_path).should be_false
        project.private_refs.should be_empty
        project.calls("systemctl").first.should eq("--user disable --now #{File.basename(file)}")
        project.cli("runner", "uninstall", "test", project.path)[2].should contain("there is no runner for the workflow test")
      end
    end

    it "removes the runner of a project that is gone" do
      with_runner do |project|
        project.install
        FileUtils.rm_rf(project.path)
        project.cli("runner", "list")[1].should contain("note      the project directory no longer exists")
        project.cli("runner", "uninstall", "test", project.path)[0].should eq(0)
        project.units.should be_empty
      end
    end

    it "lists the runners with their last results" do
      with_runner do |project|
        project.cli("runner", "list")[1].should eq("no runners are installed\n")
        project.cli("runner", "list", "--json")[1].should eq("[]\n")
        project.push("release", "release")
        project.install("--branch", "main", "--branch", "release")
        project.poll(project.runner, "broken")
        output = project.cli("runner", "list")[1]
        output.should start_with("test in #{project.path}\n  state     watching origin\n  branch    main: #{project.commit[0, 12]} failed at ")
        output.should contain("\n  branch    release: nothing tested yet\n  unit      #{project.unit}.service\n")

        runner = JSON.parse(project.cli("runner", "list", "--json")[1])[0]
        runner["workflow"].should eq("test")
        runner["project"].should eq(project.path)
        runner["remote"].should eq("origin")
        runner["branches"].should eq(["main", "release"])
        runner["active"].should eq(true)
        runner["runs"].as_h.keys.should eq(["main"])
        runner["runs"]["main"]["commit"].should eq(project.commit)
        runner["runs"]["main"]["result"].should eq("failed")

        project.active("failed")
        project.cli("runner", "list")[1].should contain("\n  state     not running\n")
        JSON.parse(project.cli("runner", "list", "--json")[1])[0]["active"].should eq(false)
      end
    end

    it "is not confused with a timer of a similar name" do
      with_runner do |project|
        project.install
        project.cli("timer", "list")[1].should eq("no timers are installed\n")
      end
    end
  end
end
