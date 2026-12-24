require "./spec_helper"

# Runs git in *root* without the user's configuration, hooks or signing.
private def git(root : String, *arguments : String) : String
  output = IO::Memory.new
  errors = IO::Memory.new
  identity = ["-c", "user.name=Spec", "-c", "user.email=spec@example.invalid"]
  status = Process.run(
    "git", identity + arguments.to_a,
    chdir: root,
    env: {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"},
    output: output, error: errors
  )
  raise "git #{arguments.join(' ')}: #{errors}" unless status.success?
  output.to_s.strip
end

private def commit_all(root : String) : String
  git(root, "init", "--quiet") unless Dir.exists?(File.join(root, ".git"))
  git(root, "add", "--all")
  git(root, "commit", "--quiet", "--message", "snapshot")
  git(root, "rev-parse", "HEAD")
end

private def alive?(pid : Int64) : Bool
  stat = File.read("/proc/#{pid}/stat")
  # The state follows the parenthesized program name; a zombie is already dead.
  stat[(stat.rindex!(')') + 2)..].char_at(0) != 'Z'
rescue File::Error
  false
end

describe "workflow engine" do
  describe "step conditions" do
    it "runs failure and always steps after a failure and keeps the first error" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: [sh, -c, "exit 3"]
              - run: [touch, skipped]
              - {when: failure, run: [touch, on-failure]}
              - {when: always, run: [sh, -c, "touch on-always; exit 4"]}
          YAML
        status, _, errors = run_cli(["run", "test", root])
        status.should eq(1)
        errors.should contain(%(workflow test step 1/4 failed with status 3))
        errors.lines.last.should contain("failed with status 3")
        File.exists?(File.join(root, "skipped")).should be_false
        File.exists?(File.join(root, "on-failure")).should be_true
        File.exists?(File.join(root, "on-always")).should be_true
      end
    end

    it "skips failure steps when everything succeeds" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: ["true"]
              - {when: failure, run: [touch, on-failure]}
              - {when: always, run: [touch, on-always]}
          YAML
        status, _, _ = run_cli(["run", "test", root])
        status.should eq(0)
        File.exists?(File.join(root, "on-failure")).should be_false
        File.exists?(File.join(root, "on-always")).should be_true
      end
    end

    it "continues past every kind of tolerated failure" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - {continue-on-error: true, run: [sh, -c, "exit 3"]}
              - {continue-on-error: true, directory: missing, run: ["true"]}
              - {continue-on-error: true, run: [packager-spec-no-such-program]}
              - {when: failure, run: [touch, on-failure]}
              - run: [touch, reached]
          YAML
        status, _, errors = run_cli(["run", "test", root])
        status.should eq(0)
        errors.should contain("step 1/5 failed with status 3")
        errors.should contain("step 2/5 directory not found: #{File.join(root, "missing")}")
        errors.should contain("could not run workflow test step 3/5")
        errors.scan("(continuing)").size.should eq(3)
        File.exists?(File.join(root, "on-failure")).should be_false
        File.exists?(File.join(root, "reached")).should be_true
      end
    end

    it "reports tolerated failures to GitHub as warnings" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{continue-on-error: true, run: ["false"]}]}
          YAML
        status, output, _ = run_cli(["run", "test", root], {"GITHUB_ACTIONS" => "true"})
        status.should eq(0)
        output.should contain("::warning title=packager::workflow test step 1/1 failed with status 1")
        output.should_not contain("::error")
      end
    end

    it "skips dependents of a failed workflow and runs independent ones" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          broken: {steps: [{run: ["false"]}]}
          dependent: {needs: [broken], steps: [{run: [touch, dependent]}]}
          independent: {steps: [{run: [touch, independent]}]}
          all: {needs: [broken, dependent, independent], steps: [{run: [touch, all]}]}
          YAML
        status, output, errors = run_cli(["run", "all", root])
        status.should eq(1)
        output.should contain("workflow dependent skipped: broken did not succeed")
        output.should contain("workflow all skipped: ")
        errors.should contain("workflow broken step 1/1 failed with status 1")
        File.exists?(File.join(root, "independent")).should be_true
        File.exists?(File.join(root, "dependent")).should be_false
        File.exists?(File.join(root, "all")).should be_false
      end
    end

    it "shows conditions in the dry run" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{run: ["true"]}, {when: failure, run: ["true"]}, {when: always, directory: sub, run: ["true"]}]}
          YAML
        _, output, _ = run_cli(["run", "test", root, "--dry-run"])
        output.should eq(<<-TEXT + "\n")
          workflow test step 1/3: "true"
          workflow test step 2/3: "true" (when failure)
          workflow test step 3/3: "true" (in sub) (when always)
          TEXT
      end
    end

    it "rejects invalid step settings" do
      {
        "timeout: 0"                => "timeout",
        "timeout: soon"             => "timeout",
        "when: sometimes"           => "when",
        "continue-on-error: \"no\"" => "continue-on-error",
      }.each do |setting, message|
        with_project do |root|
          create_workflow_project(root, %(test: {steps: [{#{setting}, run: [touch, ran]}]}))
          {["check", root], ["run", "test", root]}.each do |arguments|
            status, _, errors = run_cli(arguments)
            status.should eq(1)
            errors.should contain(message)
          end
          File.exists?(File.join(root, "ran")).should be_false
        end
      end
    end
  end

  describe "step timeouts" do
    it "stops the step together with the processes it started" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - {timeout: 1, run: [sh, -c, "sleep 60 & echo $! > child; wait"]}
              - {when: always, run: [touch, cleaned]}
          YAML
        status, errors = 0, ""
        elapsed = Time.measure { status, _, errors = run_cli(["run", "test", root]) }
        status.should eq(1)
        errors.should contain("workflow test step 1/2 timed out after 1 second")
        elapsed.should be < 10.seconds
        alive?(File.read(File.join(root, "child")).to_i64).should be_false
        File.exists?(File.join(root, "cleaned")).should be_true
      end
    end

    it "kills a step that ignores the termination request" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{timeout: 1, run: [sh, -c, "trap '' TERM; echo $$ > pid; while :; do sleep 1; done"]}]}
          YAML
        status, _, errors = run_cli(["run", "test", root])
        status.should eq(1)
        errors.should contain("timed out after 1 second")
        alive?(File.read(File.join(root, "pid")).to_i64).should be_false
      end
    end

    it "keeps the normal result of a step that finishes in time" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{timeout: 30, run: [sh, -c, "echo fine; exit 7"]}]}
          YAML
        status, output, errors = run_cli(["run", "test", root])
        status.should eq(1)
        output.should contain("fine\n")
        errors.should contain("failed with status 7")
      end
    end

    it "reports a missing program as such, not as an exit status" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{timeout: 30, run: [packager-spec-no-such-program]}]}
          YAML
        _, _, errors = run_cli(["run", "test", root])
        errors.should contain("could not run workflow test step 1/1")
      end
    end

    it "does not wait for a background process that keeps the output open" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {steps: [{run: [sh, -c, "sleep 20 & echo $! > child; echo started"]}]}
          YAML
        status, output = 0, ""
        elapsed = Time.measure { status, output, _ = run_cli(["run", "test", root]) }
        Process.signal(Signal::KILL, File.read(File.join(root, "child")).to_i64)
        status.should eq(0)
        output.should contain("started\n")
        elapsed.should be < 10.seconds
      end
    end
  end

  describe "cancellation" do
    it "stops the running step and raises" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: [sh, -c, "echo $$ > pid; exec sleep 60"]
              - {when: always, run: [touch, after]}
          YAML
        cancellation = Packager::Cancellation.new
        pid_file = File.join(root, "pid")
        spawn do
          until File.exists?(pid_file) && !File.read(pid_file).empty?
            sleep 20.milliseconds
          end
          cancellation.cancel(Signal::TERM)
        end
        runner = Packager::WorkflowRunner.new(
          root, Packager::Builder.new(root).manifest, IO::Memory.new, IO::Memory.new,
          cancellation: cancellation
        )
        error = expect_raises(Packager::Interrupted) { runner.run("test") }
        error.exit_status.should eq(143)
        alive?(File.read(pid_file).to_i64).should be_false
        File.exists?(File.join(root, "after")).should be_false
      end
    end
  end

  describe "clean checkouts" do
    it "runs the committed files and manifest and removes the checkout" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test: {steps: [{run: [sh, -c, "cat state; test ! -e untracked; pwd > \"$REPORT\"; touch made"]}]}
          YAML
        File.write(File.join(root, "state"), "committed\n")
        commit_all(root)
        File.write(File.join(root, "state"), "dirty\n")
        File.write(File.join(root, "untracked"), "")
        create_workflow_project(root, %(test: {steps: [{run: ["false"]}]}))
        report = File.tempname("packager-spec")
        begin
          status, output, errors = run_cli(
            ["run", "test", root, "--clean"], {"GITHUB_ACTIONS" => "false", "REPORT" => report}
          )
          errors.should eq("")
          status.should eq(0)
          output.should contain("committed\n")
          checkout = File.read(report).chomp
          checkout.should_not eq(root)
          Dir.exists?(checkout).should be_false
        ensure
          File.delete?(report)
        end
        File.exists?(File.join(root, "made")).should be_false
        git(root, "worktree", "list").lines.size.should eq(1)
      end
    end

    it "removes the checkout after a failure" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: ["false"]}]}))
        commit_all(root)
        status, _, _ = run_cli(["run", "test", root, "--clean"])
        status.should eq(1)
        git(root, "worktree", "list").lines.size.should eq(1)
      end
    end

    it "checks out a requested revision" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: [cat, state]}]}))
        File.write(File.join(root, "state"), "first\n")
        first = commit_all(root)
        File.write(File.join(root, "state"), "second\n")
        commit_all(root)
        _, output, _ = run_cli(["run", "test", root, "--revision", first])
        output.should contain("first\n")
        _, output, _ = run_cli(["run", "test", root, "--clean"])
        output.should contain("second\n")
        status, _, errors = run_cli(["run", "test", root, "--revision", "no-such-revision"])
        status.should eq(1)
        errors.should contain("no-such-revision")
      end
    end

    it "supports a project below the repository root" do
      with_project do |root|
        project = File.join(root, "tools", "demo")
        Dir.mkdir_p(project)
        create_workflow_project(project, %(test: {steps: [{run: [cat, ../../shared]}]}))
        File.write(File.join(root, "shared"), "from the root\n")
        commit_all(root)
        status, output, errors = run_cli(["run", "test", project, "--clean"])
        errors.should eq("")
        status.should eq(0)
        output.should contain("from the root\n")
      end
    end

    it "ignores the repository variables of a calling git hook" do
      with_project do |root|
        with_project do |other|
          create_workflow_project(root, <<-'YAML')
            test: {steps: [{run: [sh, -c, "test -z \"$GIT_DIR$GIT_INDEX_FILE\" && git log --format=%s"]}]}
            YAML
          commit_all(root)
          File.write(File.join(other, "file"), "")
          commit_all(other)
          environment = {
            "GITHUB_ACTIONS" => "false",
            "GIT_DIR"        => File.join(other, ".git"),
            "GIT_INDEX_FILE" => File.join(other, ".git", "index"),
          }
          status, output, errors = run_cli(["run", "test", root, "--clean"], environment)
          errors.should eq("")
          status.should eq(0)
          output.should contain("snapshot\n")
        end
      end
    end

    it "needs a git repository" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: [touch, ran]}]}))
        status, _, errors = run_cli(["run", "test", root, "--clean"], {"GITHUB_ACTIONS" => "false", "GIT_CEILING_DIRECTORIES" => File.dirname(root)})
        status.should eq(1)
        errors.should contain("not a git repository")
        File.exists?(File.join(root, "ran")).should be_false
      end
    end
  end
end
