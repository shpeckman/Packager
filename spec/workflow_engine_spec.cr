require "./spec_helper"

private def fake_gh(root : String, body = "exit 0") : Hash(String, String)
  fake_command(root, "gh", body)
end

private def fake_glab(root : String, body = "exit 0") : Hash(String, String)
  fake_command(root, "glab", body)
end

# Creates a committed project with *workflows* in `project` below *root*; returns its path and commit.
private def status_project(root : String, workflows : String, remote = "git@github.com:acme/demo.git") : {String, String}
  project = File.join(root, "project")
  Dir.mkdir_p(project)
  create_workflow_project(project, workflows)
  commit = commit_all(project)
  git(project, "remote", "add", "origin", remote)
  {project, commit}
end

private def calls(root : String, command : String) : Array(String)
  log = File.join(root, "#{command}.log")
  File.exists?(log) ? File.read_lines(log) : [] of String
end

private def gh_calls(root : String) : Array(String)
  calls(root, "gh")
end

private def glab_calls(root : String) : Array(String)
  calls(root, "glab")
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

  # These run the real program, because signals reach a whole process.
  describe "signals" do
    # Not the constant of the program, so that a signal missing there fails.
    signals = [Signal::INT, Signal::TERM, Signal::HUP, Signal::QUIT]
    directory = ""
    program = ""
    quiet = {"GITHUB_ACTIONS" => "false", "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"}

    before_all do
      # A shell starts background jobs with some signals ignored, and children inherit that.
      signals.each(&.reset)
      directory = File.join(Dir.tempdir, "packager-spec-#{Random::Secure.hex(8)}")
      Dir.mkdir_p(directory)
      program = File.join(directory, "packager")
      errors = IO::Memory.new
      status = Process.run(
        "crystal", ["build", "src/packager.cr", "-o", program],
        chdir: File.dirname(__DIR__), output: errors, error: errors
      )
      raise "could not build packager: #{errors}" unless status.success?
    end

    after_all { FileUtils.rm_rf(directory) }

    it "stops the step and exits with 128 plus the signal number" do
      signals.each do |signal|
        with_project do |root|
          create_workflow_project(root, <<-YAML)
            test:
              steps:
                - run: [sh, -c, "echo $$ > pid; exec sleep 60"]
                - {when: always, run: [touch, after]}
            YAML
          errors = IO::Memory.new
          process = Process.new(program, ["run", "test", root], env: quiet, error: errors)
          pid = step_pid(File.join(root, "pid"))
          process.signal(signal)
          finish(process).exit_code.should eq(128 + signal.value)
          errors.to_s.should contain("interrupted by SIG#{signal}")
          alive?(pid).should be_false
          File.exists?(File.join(root, "after")).should be_false
        end
      end
    end

    it "reports an interruption that also reached the step" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: [sh, -c, "echo $$ > pid; exec sleep 60"]
              - {when: always, run: [touch, after]}
          YAML
        # Ctrl-C signals the whole process group; setsid gives the program its own.
        process = Process.new("setsid", [program, "run", "test", root], env: quiet)
        pid = step_pid(File.join(root, "pid"))
        Process.signal(Signal::INT, -process.pid)
        finish(process).exit_code.should eq(130)
        alive?(pid).should be_false
        File.exists?(File.join(root, "after")).should be_false
      end
    end

    it "keeps ignoring a signal that its caller ignores" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: [sh, -c, "echo $$ > pid; until [ -e continue ]; do sleep 0.05; done"]
              - run: [touch, after]
          YAML
        process = Process.new("sh", ["-c", %(trap "" HUP; exec "$@"), "sh", program, "run", "test", root], env: quiet)
        step_pid(File.join(root, "pid"))
        process.signal(Signal::HUP)
        # Time for a wrongly handled signal to stop the step.
        sleep 300.milliseconds
        File.touch(File.join(root, "continue"))
        finish(process).exit_code.should eq(0)
        File.exists?(File.join(root, "after")).should be_true
      end
    end

    it "removes the clean checkout" do
      with_project do |root|
        temporary = File.join(root, "tmp")
        Dir.mkdir_p(temporary)
        project, _ = status_project(root, %(test: {steps: [{run: [sh, -c, "echo $$ > '#{root}/pid'; exec sleep 60"]}]}))
        process = Process.new(program, ["run", "test", project, "--clean"], env: quiet.merge({"TMPDIR" => temporary}))
        pid = step_pid(File.join(root, "pid"))
        Dir.children(temporary).should_not be_empty
        process.signal(Signal::TERM)
        finish(process).exit_code.should eq(143)
        alive?(pid).should be_false
        Dir.children(temporary).should be_empty
        git(project, "worktree", "list").lines.size.should eq(1)
      end
    end

    it "removes the clean checkout when its output is closed" do
      with_project do |root|
        temporary = File.join(root, "tmp")
        Dir.mkdir_p(temporary)
        project, _ = status_project(root, %(test: {secrets: [SPEC_TOKEN], steps: [{run: [sh, -c, "yes packaged | head -n 500000"]}]}))
        process = Process.new(
          program, ["run", "test", project, "--clean"],
          env: quiet.merge({"TMPDIR" => temporary, "SPEC_TOKEN" => "s3cr3t-value"}),
          output: Process::Redirect::Pipe
        )
        process.output.gets
        process.output.close
        finish(process).success?.should be_false
        Dir.children(temporary).should be_empty
        git(project, "worktree", "list").lines.size.should eq(1)
      end
    end

    it "gives the commit an error status" do
      with_project do |root|
        project, commit = status_project(root, %(test: {steps: [{run: [sh, -c, "echo $$ > '#{root}/pid'; exec sleep 60"]}]}))
        process = Process.new(program, ["run", "test", project, "--clean", "--status"], env: quiet.merge(fake_gh(root)))
        step_pid(File.join(root, "pid"))
        process.signal(Signal::TERM)
        finish(process).exit_code.should eq(143)
        calls = gh_calls(root)
        calls.size.should eq(2)
        calls.each(&.should(contain("statuses/#{commit}")))
        calls[0].should contain("state=pending")
        calls[1].should contain("state=error")
        calls[1].should contain("description=Interrupted")
      end
    end

    it "stops a runner, which tests the interrupted commit again after a restart" do
      with_project do |root|
        root = File.realpath(root)
        temporary = File.join(root, "tmp")
        Dir.mkdir_p(temporary)
        project, commit = status_project(root, %(test: {steps: [{run: [sh, -c, "[ -e '#{root}/fast' ] || { echo $$ > '#{root}/pid'; exec sleep 60; }"]}]}))
        remote = File.join(root, "remote.git")
        git(root, "init", "--bare", "--quiet", remote)
        git(project, "remote", "set-url", "origin", remote)
        git(project, "push", "--quiet", "origin", "HEAD:refs/heads/main")
        git(project, "remote", "set-url", "--push", "origin", "git@github.com:acme/demo.git")
        environment = quiet.merge(fake_gh(root)).merge({
          "TMPDIR"         => temporary,
          "XDG_STATE_HOME" => File.join(root, "state"),
          "XDG_CACHE_HOME" => File.join(root, "cache"),
        })
        command = ["runner", "watch", "--remote", "origin", "--branch", "main", "--status", "test", project]
        states = -> { Dir.glob(File.join(root, "state/packager/runners/*.json")) }

        process = Process.new(program, command, env: environment)
        pid = step_pid(File.join(root, "pid"))
        process.signal(Signal::TERM)
        finish(process).exit_code.should eq(143)
        alive?(pid).should be_false
        Dir.children(temporary).should be_empty
        git(project, "worktree", "list").lines.size.should eq(1)
        states.call.should be_empty
        gh_calls(root).last.should contain("description=Interrupted")

        File.touch(File.join(root, "fast"))
        process = Process.new(program, command, env: environment)
        eventually(20.seconds) { states.call.any? { |path| File.read(path).includes?(commit) } }.should be_true
        # It is waiting for the next look at the remote now.
        process.signal(Signal::TERM)
        finish(process).exit_code.should eq(143)
        gh_calls(root).last.should contain("state=success")
        git(project, "worktree", "list").lines.size.should eq(1)
      end
    end
  end

  describe "process trees" do
    it "stops what a step without a timeout started" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            steps:
              - run: [sh, -c, "sleep 60 & echo $! > pid; wait; true"]
          YAML
        cancellation = Packager::Cancellation.new
        pid_file = File.join(root, "pid")
        spawn do
          eventually { File.exists?(pid_file) && File.read(pid_file).ends_with?('\n') }
          cancellation.cancel(Signal::TERM)
        end
        runner = Packager::WorkflowRunner.new(
          root, Packager::Builder.new(root).manifest, IO::Memory.new, IO::Memory.new,
          cancellation: cancellation
        )
        expect_raises(Packager::Interrupted) { runner.run("test") }
        alive?(File.read(pid_file).to_i64).should be_false
      end
    end

    it "keeps masking the output of a process that outlives its step" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            secrets: [TOKEN]
            steps:
              - run: [sh, -c, '(sleep 3; echo "late $TOKEN"; echo survived > server) & echo up']
              - run: [sleep, "2"]
          YAML
        status, output, errors = run_cli(["run", "test", root], {"GITHUB_ACTIONS" => "false", "TOKEN" => "s3cr3t"})
        errors.should eq("")
        status.should eq(0)
        output.should contain("late ***\n")
        File.read(File.join(root, "server")).should eq("survived\n")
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

    it "takes an absolute manifest path from the commit" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: [echo, committed]}]}))
        commit_all(root)
        create_workflow_project(root, %(test: {steps: [{run: [echo, modified]}]}))
        status, output, errors = run_cli(["run", "test", root, "--clean", "--config", File.join(root, "packager.yml")])
        errors.should eq("")
        status.should eq(0)
        output.should contain("committed\n")
        with_project do |other|
          create_workflow_project(other, %(test: {steps: [{run: ["true"]}]}))
          status, _, errors = run_cli(["run", "test", root, "--clean", "--config", File.join(other, "packager.yml")])
          status.should eq(1)
          errors.should contain("is outside the repository")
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

  describe "matrix" do
    it "runs one job per combination with the values filled in" do
      with_project do |root|
        Dir.mkdir(File.join(root, "dir-a"))
        Dir.mkdir(File.join(root, "dir-b"))
        create_workflow_project(root, <<-'YAML')
          test:
            matrix: {dir: [a, b], python: ["3.9", "3.10"]}
            env: {VERSION: "py{matrix.python}"}
            steps:
              - name: "on {matrix.python}"
                directory: "dir-{matrix.dir}"
                env: {BOTH: "{matrix.dir}{matrix.python}"}
                run: [sh, -c, "echo \"$(basename \"$PWD\") $VERSION $BOTH {matrix.python} {other} ${HOME:+{}}\""]
          YAML
        status, output, errors = run_cli(["run", "test", root])
        errors.should eq("")
        status.should eq(0)
        output.lines.reject(&.starts_with?("workflow")).should eq([
          "dir-a py3.9 a3.9 3.9 {other} {}",
          "dir-a py3.10 a3.10 3.10 {other} {}",
          "dir-b py3.9 b3.9 3.9 {other} {}",
          "dir-b py3.10 b3.10 3.10 {other} {}",
        ])
        output.should contain("workflow test (dir=a, python=3.9) step 1/1 (on 3.9): ")
      end
    end

    it "lists every combination in a dry run" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {matrix: {os: [x, y]}, steps: [{run: [echo, "{matrix.os}"]}]}
          YAML
        status, output, _ = run_cli(["run", "test", root, "--dry-run"])
        status.should eq(0)
        output.should eq(%(workflow test (os=x) step 1/1: "echo" "x"\nworkflow test (os=y) step 1/1: "echo" "y"\n))
      end
    end

    it "does not expand placeholders inside values" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {matrix: {a: ["{matrix.b}"], b: [z]}, steps: [{run: [echo, "{matrix.a}"]}]}
          YAML
        _, output, _ = run_cli(["run", "test", root, "--dry-run"])
        output.should contain(%("echo" "{matrix.b}"))
      end
    end

    it "finishes the other combinations after a failure and skips dependents" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {matrix: {code: ["0", "3", "1"]}, steps: [{run: [sh, -c, "touch ran-{matrix.code}; exit {matrix.code}"]}]}
          all: {needs: [test], steps: [{run: [touch, ran-all]}]}
          YAML
        status, output, errors = run_cli(["run", "all", root])
        status.should eq(1)
        %w[0 3 1].each { |code| File.exists?(File.join(root, "ran-#{code}")).should be_true }
        File.exists?(File.join(root, "ran-all")).should be_false
        output.should contain("workflow all skipped: test did not succeed\n")
        errors.lines.size.should eq(2)
        errors.lines[0].should contain("workflow test (code=1) step 1/1 failed with status 1")
        errors.lines[1].should contain("workflow test (code=3) step 1/1 failed with status 3")
      end
    end

    it "rejects invalid matrices before running anything" do
      many = (1..17).map { |value| %("#{value}") }.join(", ")
      {
        %(test: {matrix: {a: [x]}, steps: [{run: [touch, ran]}, {run: [echo, "{matrix.b}"]}]})                 => %(unknown matrix key "b"),
        %(test: {steps: [{run: [touch, ran]}, {run: [echo, "{matrix.b}"]}]})                                   => %(unknown matrix key "b"),
        %(test: {matrix: {a: []}, steps: [{run: [touch, ran]}]})                                               => "matrix",
        %(test: {matrix: {a: [3.10]}, steps: [{run: [touch, ran]}]})                                           => "matrix",
        %(test: {matrix: {"a b": [x]}, steps: [{run: [touch, ran]}]})                                          => "matrix",
        %(test: {matrix: {a: [x, x]}, steps: [{run: [touch, ran]}]})                                           => "Items 0 and 1 are equal",
        %(test: {matrix: {a: ["x\\ny"]}, steps: [{run: [touch, ran]}]})                                        => "must not contain null bytes or line breaks",
        %(test: {matrix: {a: [#{many}], b: [#{many}]}, steps: [{run: [touch, ran]}]})                          => "more than 256 combinations",
        %(test: {matrix: {a: [x, ../..]}, steps: [{run: [touch, ran]}, {directory: "{matrix.a}", run: [ls]}]}) => "directory",
      }.each do |workflows, message|
        with_project do |root|
          create_workflow_project(root, workflows)
          [["check", root], ["run", "test", root]].each do |arguments|
            status, _, errors = run_cli(arguments)
            status.should eq(1)
            errors.should contain(message)
          end
          File.exists?(File.join(root, "ran")).should be_false
        end
      end
    end
  end

  describe "parallel jobs" do
    # Each job waits for the file of the other one, so they only pass side by side.
    meeting = <<-'YAML'
      test:
        matrix: {pair: ["1 2", "2 1"]}
        steps:
          - timeout: 10
            run: [sh, -c, "set -- {matrix.pair}; echo begin $1; touch at-$1; until test -e at-$2; do sleep 0.05; done; echo oops $1 >&2; echo end $1"]
      YAML

    it "runs jobs at the same time without mixing their output" do
      with_project do |root|
        create_workflow_project(root, meeting)
        status, output, errors = run_cli(["run", "test", root, "--jobs", "2"])
        errors.should eq("")
        status.should eq(0)
        output.should contain("workflow test (pair=1 2) started\nworkflow test (pair=2 1) started\n")
        output.should contain("begin 1\noops 1\nend 1\n")
        output.should contain("begin 2\noops 2\nend 2\n")
      end
    end

    it "keeps GitHub groups whole" do
      with_project do |root|
        create_workflow_project(root, meeting)
        _, output, _ = run_cli(["run", "test", root, "-j2"], {"GITHUB_ACTIONS" => "true"})
        markers = output.lines.select(&.starts_with?("::")).map { |line| line.split("::")[1] }
        markers.map(&.split(' ').first).should eq(%w[group endgroup group endgroup])
      end
    end

    it "keeps earlier output when a step reopens its output" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test:
            matrix: {a: ["1", "2"]}
            steps:
              - run: [echo, "first {matrix.a}"]
              - run: [sh, -c, "echo second; echo third > /dev/stdout; echo data | tee /dev/stderr > /dev/null; echo fourth"]
          YAML
        status, output, errors = run_cli(["run", "test", root, "--jobs", "2"])
        errors.should eq("")
        status.should eq(0)
        output.should_not contain('\0')
        %w[1 2].each { |value| output.should contain("first #{value}\n") }
        output.scan("second\nthird\ndata\nfourth\n").size.should eq(2)
      end
    end

    it "ends a group on its own line" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: [printf, "no newline"]}]}))
        _, output, _ = run_cli(["run", "test", root, "-j2"], {"GITHUB_ACTIONS" => "true"})
        output.should contain("no newline\n::endgroup::\n")
      end
    end

    it "waits for every combination of a needed workflow" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          build: {matrix: {wait: ["0", "0.4"]}, steps: [{run: [sh, -c, "sleep {matrix.wait}; touch built-{matrix.wait}"]}]}
          all: {needs: [build], steps: [{run: [ls, built-0, built-0.4]}]}
          YAML
        status, _, errors = run_cli(["run", "all", root, "--jobs", "4"])
        errors.should eq("")
        status.should eq(0)
      end
    end

    it "reports every failure and skips dependents" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          one: {steps: [{run: [sh, -c, "exit 3"]}]}
          two: {steps: [{run: [sh, -c, "exit 4"]}]}
          all: {needs: [one, two], steps: [{run: [touch, ran]}]}
          YAML
        status, output, errors = run_cli(["run", "all", root, "--jobs", "2"])
        status.should eq(1)
        errors.should contain("failed with status 3")
        errors.should contain("failed with status 4")
        output.should contain("workflow all skipped: ")
        File.exists?(File.join(root, "ran")).should be_false
      end
    end

    it "does not wait for a process that a step leaves behind" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {matrix: {n: ["1", "2"]}, steps: [{run: [sh, -c, "sleep 30 & echo $! > pid-{matrix.n}; echo done {matrix.n}"]}]}
          YAML
        status, output = 0, ""
        begin
          elapsed = Time.measure { status, output, _ = run_cli(["run", "test", root, "--jobs", "2"]) }
          status.should eq(0)
          output.should contain("done 1\n")
          output.should contain("done 2\n")
          elapsed.should be < 10.seconds
        ensure
          Dir.glob(File.join(root, "pid-*")) { |path| Process.signal(Signal::KILL, File.read(path).to_i64) }
        end
      end
    end

    it "stops every running job when cancelled" do
      with_project do |root|
        create_workflow_project(root, <<-YAML)
          test: {matrix: {n: ["1", "2", "3"]}, steps: [{run: [sh, -c, "echo $$ > tmp-{matrix.n}; mv tmp-{matrix.n} pid-{matrix.n}; exec sleep 30"]}]}
          YAML
        manifest = Packager::Builder.new(root).manifest
        cancellation = Packager::Cancellation.new
        paths = {"1", "2"}.map { |n| File.join(root, "pid-#{n}") }
        spawn do
          until paths.all? { |path| File.exists?(path) }
            sleep 20.milliseconds
          end
          cancellation.cancel(Signal::TERM)
        end
        output = IO::Memory.new
        runner = Packager::WorkflowRunner.new(root, manifest, output, output, cancellation: cancellation, parallel: 2)
        expect_raises(Packager::Interrupted) { runner.run("test") }
        paths.each { |path| alive?(File.read(path).to_i64).should be_false }
        File.exists?(File.join(root, "pid-3")).should be_false
      end
    end

    it "rejects invalid job counts" do
      with_project do |root|
        create_workflow_project(root, %(test: {steps: [{run: [touch, ran]}]}))
        %w[0 -1 x].each do |jobs|
          status, _, errors = run_cli(["run", "test", root, "--jobs=#{jobs}"])
          status.should eq(1)
          errors.should contain("--jobs must be a whole number of at least 1")
        end
        File.exists?(File.join(root, "ran")).should be_false
      end
    end
  end

  describe "exported variables" do
    it "passes them to the later steps of the workflow" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            env: {MODE: workflow, KEPT: workflow}
            steps:
              - run: [sh, -c, 'echo "MODE=exported" >> "$PACKAGER_ENV"; printf "NOTES<<END\none\ntwo\nEND\n" >> "$PACKAGER_ENV"']
              - run: [sh, -c, 'echo "first: $MODE $KEPT"; echo "$NOTES"']
              - run: [sh, -c, 'echo "second: $MODE"']
                env: {MODE: step}
              - run: [sh, -c, 'echo "third: $MODE"']
          YAML
        status, output, errors = run_cli(["run", "test", root])
        errors.should eq("")
        status.should eq(0)
        output.should contain("first: exported workflow\none\ntwo\n")
        output.should contain("second: step\n")
        output.should contain("third: exported\n")
      end
    end

    it "keeps them inside one workflow and one matrix combination" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          one:
            matrix: {n: ["1", "2"]}
            steps:
              - run: [sh, -c, 'echo "{matrix.n} sees ${VALUE-nothing}"; echo "VALUE={matrix.n}" >> "$PACKAGER_ENV"']
          two: {needs: [one], steps: [{run: [sh, -c, 'echo "two sees ${VALUE-nothing}"']}]}
          YAML
        status, output, _ = run_cli(["run", "two", root])
        status.should eq(0)
        output.should contain("1 sees nothing\n")
        output.should contain("2 sees nothing\n")
        output.should contain("two sees nothing\n")
      end
    end

    it "gives cleanup steps the variables of a failed step" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            steps:
              - run: [sh, -c, 'echo "ID=42" >> "$PACKAGER_ENV"; exit 3']
              - run: [sh, -c, 'echo "stopping $ID"']
                when: always
          YAML
        status, output, errors = run_cli(["run", "test", root])
        status.should eq(1)
        output.should contain("stopping 42\n")
        errors.should contain("failed with status 3")
      end
    end

    it "fails a step that writes invalid exports" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            steps:
              - run: [sh, -c, 'echo "PACKAGER_NAME=other" >> "$PACKAGER_ENV"']
              - run: [touch, ran]
          YAML
        status, _, errors = run_cli(["run", "test", root])
        status.should eq(1)
        errors.should contain("PACKAGER_ENV line 1")
        errors.should contain("PACKAGER_NAME")
        File.exists?(File.join(root, "ran")).should be_false
      end
    end

    it "ignores a removed export file and leaves nothing behind" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            steps:
              - run: [sh, -c, 'echo "$PACKAGER_ENV" > path; rm "$PACKAGER_ENV"']
              - run: [sh, -c, 'echo "LATE=yes" >> "$PACKAGER_ENV"']
              - run: [sh, -c, 'echo "late: $LATE"']
          YAML
        status, output, errors = run_cli(["run", "test", root])
        errors.should eq("")
        status.should eq(0)
        output.should contain("late: yes\n")
        path = File.read(File.join(root, "path")).chomp
        path.starts_with?(root).should be_false
        Dir.exists?(File.dirname(path)).should be_false
      end
    end

    it "fails only the step that exports too much" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            steps:
              - continue-on-error: true
                run: [sh, -c, 'head -c 2000000 /dev/zero | tr "\\0" x > "$PACKAGER_ENV"']
              - continue-on-error: true
                run: [sh, -c, '{ printf BIG=; head -c 200000 /dev/zero | tr "\\0" x; echo; } > "$PACKAGER_ENV"']
              - run: [sh, -c, 'echo "after ${BIG:-unset}"']
          YAML
        status, output, errors = run_cli(["run", "test", root])
        status.should eq(0)
        errors.lines.count(&.ends_with?("(continuing)")).should eq(2)
        output.should contain("after unset\n")
      end
    end

    it "removes read-only directories but not what links point to" do
      with_project do |root|
        outside = File.join(root, "outside")
        Dir.mkdir_p(outside)
        File.write(File.join(outside, "keep"), "")
        File.chmod(outside, 0o500)
        directory = Packager::TemporaryDirectory.create("spec")
        Dir.mkdir_p(File.join(directory, "a/b"))
        File.write(File.join(directory, "a/b/file"), "")
        File.symlink(outside, File.join(directory, "a/link"))
        File.chmod(File.join(directory, "a/b"), 0o500)
        File.chmod(File.join(directory, "a"), 0o500)
        warnings = IO::Memory.new
        Packager::TemporaryDirectory.remove(directory, warnings)
        warnings.to_s.should eq("")
        Dir.exists?(directory).should be_false
        File.exists?(File.join(outside, "keep")).should be_true
        File.info(outside).permissions.value.should eq(0o500)
        File.chmod(outside, 0o700)
      end
    end

    it "parses assignments and multiline values" do
      parsed = Packager::ExportedEnvironment.parse("A=1\n\nB=x=y\nC<<EOF\none\n\nD=2\nEOF\nE=a<<b\nA=3\nF=\n")
      parsed.should eq({"A" => "3", "B" => "x=y", "C" => "one\n\nD=2", "E" => "a<<b", "F" => ""})
    end

    it "rejects malformed exports without showing their values" do
      {
        "A=1\nhidden"       => "line 2",
        "A<<\nhidden"       => "empty delimiter",
        "A<<END\nhidden\n"  => "missing its closing delimiter",
        "=hidden"           => "PACKAGER_ENV line 1",
        "PACKAGER_X=hidden" => "reserved",
        "TOKEN=hidden"      => "must not replace the secret TOKEN",
        "A=\xFFhidden"      => "valid UTF-8",
      }.each do |content, message|
        error = expect_raises(Packager::Error, message) { Packager::ExportedEnvironment.parse(content, ["TOKEN"]) }
        error.message.to_s.should_not contain("hidden")
      end
    end
  end

  describe "secrets" do
    secret = {"GITHUB_ACTIONS" => "false", "DEMO_TOKEN" => "s3cr3t-value"}

    it "masks them in output, commands and failures" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            secrets: [DEMO_TOKEN]
            steps:
              - run: [sh, -c, 'echo "out $DEMO_TOKEN"; echo "err $DEMO_TOKEN" >&2; test "$DEMO_TOKEN" = s3cr3t-value && touch matched; exit 5']
          YAML
        [["--jobs=1"], ["--jobs=2"]].each do |options|
          status, output, errors = run_cli(["run", "test", root] + options, secret)
          status.should eq(1)
          (output + errors).should_not contain("s3cr3t-value")
          output.should contain("out ***\n")
          (output + errors).should contain("err ***\n")
          errors.should contain("failed with status 5")
          errors.should contain("= *** &&")
          File.exists?(File.join(root, "matched")).should be_true
        end
      end
    end

    it "masks parallel jobs and GitHub annotations" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            matrix: {n: ["1", "2"]}
            secrets: [DEMO_TOKEN]
            steps: [{run: [sh, -c, 'echo "{matrix.n} $DEMO_TOKEN"; : s3cr3t-value; exit 1']}]
          YAML
        status, output, errors = run_cli(["run", "test", root, "-j2"], secret.merge({"GITHUB_ACTIONS" => "true"}))
        status.should eq(1)
        (output + errors).should_not contain("s3cr3t-value")
        output.should contain("1 ***\n")
        output.should contain("2 ***\n")
        output.should contain("::error")
      end
    end

    it "masks a value that a step writes in pieces" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            secrets: [DEMO_TOKEN]
            steps: [{run: [sh, -c, 'printf s3cr; sleep 0.2; printf "3t-value\n"; printf s3cr']}]
          YAML
        status, output, _ = run_cli(["run", "test", root], secret)
        status.should eq(0)
        output.should contain("***\ns3cr")
        output.should_not contain("s3cr3t-value")
      end
    end

    it "stops before the first step when one is missing or empty" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          first: {steps: [{run: [touch, ran]}]}
          test: {needs: [first], secrets: [DEMO_TOKEN, DEMO_ABSENT], steps: [{run: [touch, ran]}]}
          YAML
        status, _, errors = run_cli(["run", "test", root], {"GITHUB_ACTIONS" => "false", "DEMO_TOKEN" => ""})
        status.should eq(1)
        errors.should contain("secrets not set in the environment: DEMO_TOKEN, DEMO_ABSENT")
        File.exists?(File.join(root, "ran")).should be_false
        run_cli(["run", "test", root, "--dry-run"])[0].should eq(0)
      end
    end

    it "masks the dry run" do
      with_project do |root|
        create_workflow_project(root, %(test: {secrets: [DEMO_TOKEN], steps: [{run: [echo, s3cr3t-value]}]}))
        status, output, _ = run_cli(["run", "test", root, "--dry-run"], secret)
        status.should eq(0)
        output.should contain("***")
        output.should_not contain("s3cr3t-value")
      end
    end

    it "does not wait for a process that a step leaves behind" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test: {secrets: [DEMO_TOKEN], steps: [{run: [sh, -c, 'sleep 30 & echo $! > pid; echo "end $DEMO_TOKEN"']}]}
          YAML
        status, output = 0, ""
        begin
          elapsed = Time.measure { status, output, _ = run_cli(["run", "test", root], secret) }
          status.should eq(0)
          output.should contain("end ***\n")
          elapsed.should be < 10.seconds
        ensure
          Process.signal(Signal::KILL, File.read(File.join(root, "pid")).to_i64)
        end
      end
    end

    it "rejects invalid declarations" do
      {
        %(test: {secrets: [PACKAGER_X], steps: [{run: ["true"]}]})     => "/workflows/test/secrets/0",
        %(test: {secrets: ["A=B"], steps: [{run: ["true"]}]})          => "/workflows/test/secrets/0",
        %(test: {secrets: [A, A], steps: [{run: ["true"]}]})           => "/workflows/test/secrets: Items 0 and 1 are equal",
        %(test: {secrets: [A], env: {A: x}, steps: [{run: ["true"]}]}) => "must not set its secret A in env",
        %(test: {secrets: [A], steps: [{run: ["true"], env: {A: x}}]}) => "must not set its secret A in env",
      }.each do |workflows, message|
        with_project do |root|
          create_workflow_project(root, workflows)
          status, _, errors = run_cli(["check", root])
          status.should eq(1)
          errors.should contain(message)
        end
      end
    end

    it "masks a secret with special characters in a start failure" do
      with_project do |root|
        create_workflow_project(root, <<-'YAML')
          test:
            secrets: [TOKEN]
            matrix: {a: ["1"]}
            steps:
              - run: ['./se"cr\et#{x}']
          YAML
        status, output, errors = run_cli(["run", "test", root], {"GITHUB_ACTIONS" => "false", "TOKEN" => "se\"cr\\et\#{x}"})
        status.should eq(1)
        errors.should contain("could not run")
        (output + errors).should_not contain("cr")
      end
    end

    it "masks repetitive output in linear time" do
      output = IO::Memory.new
      masked = Packager::MaskedIO.new(output, Packager::Masker.new(["a" * 2000 + "b"]))
      elapsed = Time.measure do
        2000.times { masked << "a" * 500 }
        masked.finish
      end
      output.bytesize.should eq(1_000_000)
      elapsed.should be < 5.seconds
    end

    it "masks overlapping and multiline values" do
      Packager::Masker.new(["abcd", "cdef", "abc"]).mask("x abcdef y abc z").should eq("x *** y *** z")
      key = Packager::Masker.new(["-----BEGIN-----\nMIIEow\n}\n-----END-----\n"])
      key.mask("a -----BEGIN-----\nMIIEow\n}\n-----END----- b").should eq("a *** b")
      key.mask("line MIIEow and }").should eq("line *** and }")
      Packager::Masker.new([""]).empty?.should be_true
    end

    it "masks a value at every split position" do
      text = "a s3cr3t-value b s3cr3t-valu"
      (0..text.size).each do |position|
        output = IO::Memory.new
        masked = Packager::MaskedIO.new(output, Packager::Masker.new(["s3cr3t-value"]))
        masked << text[0, position]
        masked << text[position..]
        masked.finish
        output.to_s.should eq("a *** b s3cr3t-valu")
      end
    end
  end

  describe "commit status" do
    it "recognizes repositories in push URLs" do
      {
        "https://github.com/acme/demo.git"           => "github.com acme/demo",
        "https://user@github.com/acme/demo"          => "github.com acme/demo",
        "git@github.com:acme/demo.git"               => "github.com acme/demo",
        "ssh://git@github.com/acme/demo.git"         => "github.com acme/demo",
        "ssh://git@ssh.github.com:443/acme/demo.git" => "github.com acme/demo",
        "/srv/git/demo.git"                          => nil,
        "../demo"                                    => nil,
        "file:///srv/demo.git"                       => nil,
        "https://gitlab.com/group/subgroup/demo"     => "gitlab.com group/subgroup/demo",
        "ssh://git@altssh.gitlab.com:443/a/demo.git" => "gitlab.com a/demo",
        "https://gitlab.com/group/../demo"           => nil,
      }.each do |url, expected|
        repository = Packager::Repository.parse(url)
        repository.try { |found| "#{found.host} #{found}" }.should eq(expected)
      end
    end

    it "reports a passed workflow" do
      with_project do |root|
        project, commit = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        status, _, errors = run_cli(["run", "test", project, "--clean", "--status"], fake_gh(root))
        errors.should eq("")
        status.should eq(0)
        calls = gh_calls(root)
        calls.size.should eq(2)
        calls.each { |call| call.should contain("repos/acme/demo/statuses/#{commit} ") }
        calls.each { |call| call.should contain("context=packager/test") }
        calls[0].should contain("state=pending")
        calls[1].should contain("state=success")
      end
    end

    it "reports a failed workflow without its error text" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["false"]}]}))
        status, _, _ = run_cli(["run", "test", project, "--clean", "--status"], fake_gh(root))
        status.should eq(1)
        calls = gh_calls(root)
        calls.size.should eq(2)
        calls[1].should contain("state=failure")
        calls[1].should match(/description=Failed after \S+$/)
      end
    end

    it "keeps the workflow failure when the final status cannot be set" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["false"]}]}))
        environment = fake_gh(root, %(case "$*" in (*state=pending*) exit 0;; esac\necho "gh: Not Found (HTTP 404)" >&2\nexit 1))
        status, _, errors = run_cli(["run", "test", project, "--clean", "--status"], environment)
        status.should eq(1)
        errors.should contain("could not set the status of")
        errors.should contain("false")
      end
    end

    it "fails when a status is refused" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        environment = fake_gh(root, %(echo "gh: Not Found (HTTP 404)" >&2\nexit 1))
        status, _, errors = run_cli(["run", "test", project, "--clean", "--status"], environment)
        status.should eq(1)
        errors.should contain("on acme/demo")
      end
    end

    it "waits until the commit is available" do
      with_project do |root|
        body = %(test "$(wc -l < '#{root}/gh.log')" -ge 3 && exit 0\necho "gh: No commit found for SHA (HTTP 422)" >&2\nexit 1)
        repository = Packager::Repository.new("github.com", "acme", "demo")
        with_environment(fake_gh(root, body)) do
          Packager::CommitStatus.new(repository, "a" * 40, "test")
            .post_when_available(Packager::CommitStatus::State::Success, "Passed", 1.second, 1.millisecond)
        end
        gh_calls(root).size.should eq(3)
      end
    end

    it "stops waiting at its limit and at a refusal" do
      with_project do |root|
        repository = Packager::Repository.new("github.com", "acme", "demo")
        report = Packager::CommitStatus.new(repository, "a" * 40, "test")
        with_environment(fake_gh(root, %(echo "gh: No commit found for SHA (HTTP 422)" >&2\nexit 1))) do
          expect_raises(Packager::CommitStatus::Unavailable) do
            report.post_when_available(Packager::CommitStatus::State::Success, "Passed", 5.milliseconds, 1.millisecond)
          end
        end
        File.delete(File.join(root, "gh.log"))
        with_environment(fake_gh(root, "exit 4")) do
          expect_raises(Packager::Error) do
            report.post_when_available(Packager::CommitStatus::State::Success, "Passed", 1.minute, 1.millisecond)
          end
        end
        gh_calls(root).size.should eq(1)
      end
    end

    it "retries the final status after a passing failure" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        environment = fake_gh(root, <<-SH)
          case "$*" in *state=pending*) exit 0;; esac
          test -e '#{root}/tried' && exit 0
          touch '#{root}/tried'
          echo "gh: Bad Gateway (HTTP 502)" >&2
          exit 1
          SH
        status, _, errors = run_cli(["run", "test", project, "--clean", "--status"], environment)
        errors.should_not contain("could not set")
        status.should eq(0)
        gh_calls(root).count(&.includes?("state=success")).should eq(2)
      end
    end

    it "reports a workflow to GitLab" do
      with_project do |root|
        project, commit = status_project(root, %(test: {steps: [{run: ["false"]}]}), "git@gitlab.com:acme/tools/demo.git")
        status, _, _ = run_cli(["run", "test", project, "--clean", "--status"], fake_glab(root))
        status.should eq(1)
        calls = glab_calls(root)
        calls.size.should eq(2)
        calls.each { |call| call.should contain("--hostname gitlab.com ") }
        calls.each { |call| call.should contain("projects/acme%2Ftools%2Fdemo/statuses/#{commit} ") }
        calls.each { |call| call.should contain("name=packager/test") }
        calls[0].should contain("state=pending")
        calls[1].should contain("state=failed")
        calls[1].should match(/description=Failed after \S+$/)
      end
    end

    it "waits until GitLab has the commit" do
      with_project do |root|
        body = %(test "$(wc -l < '#{root}/glab.log')" -ge 3 && exit 0\necho "glab: 404 Commit Not Found (HTTP 404)" >&2\nexit 1)
        repository = Packager::Repository.new("gitlab.com", "acme", "demo")
        with_environment(fake_glab(root, body)) do
          Packager::CommitStatus.new(repository, "a" * 40, "test")
            .post_when_available(Packager::CommitStatus::State::Success, "Passed", 1.second, 1.millisecond)
        end
        glab_calls(root).size.should eq(3)
      end
    end

    it "stops at a refusal by GitLab" do
      with_project do |root|
        repository = Packager::Repository.new("gitlab.com", "acme", "demo")
        report = Packager::CommitStatus.new(repository, "a" * 40, "test")
        ["glab: 403 Forbidden (HTTP 403)", "glab: HTTP 401"].each do |message|
          with_environment(fake_glab(root, %(echo "#{message}" >&2\nexit 1))) do
            error = expect_raises(Packager::Error, message) do
              report.post_when_available(Packager::CommitStatus::State::Success, "Passed", 1.minute, 1.millisecond)
            end
            error.should_not be_a(Packager::CommitStatus::Unavailable)
          end
        end
        glab_calls(root).size.should eq(2)
      end
    end

    it "accepts a GitLab status that is already pending" do
      with_project do |root|
        repository = Packager::Repository.new("gitlab.com", "acme", "demo")
        report = Packager::CommitStatus.new(repository, "a" * 40, "test")
        body = %(echo "glab: Cannot transition status via :enqueue from :pending (HTTP 400)" >&2\nexit 1)
        with_environment(fake_glab(root, body)) do
          report.post(Packager::CommitStatus::State::Pending, "Running")
          expect_raises(Packager::CommitStatus::Unavailable) do
            report.post(Packager::CommitStatus::State::Success, "Passed")
          end
        end
      end
    end

    it "limits how long a command may take" do
      elapsed = Time.measure do
        expect_raises(Packager::Command::TimedOut, "did not finish within") do
          Packager::Command.run("sleep", ["30"], limit: 1.second)
        end
      end
      elapsed.should be < 10.seconds
    end

    it "accepts only hosts that serve GitHub or GitLab" do
      with_project do |root|
        with_environment(fake_gh(root, %(echo '{"hosts":{}}')).merge({"GH_HOST" => "git.example.invalid"})) do
          Packager::Repository.resolve("https://github.com/acme/demo.git").to_s.should eq("acme/demo")
          Packager::Repository.resolve("https://git.example.invalid/acme/demo.git").to_s.should eq("acme/demo")
          Packager::Repository.resolve("https://gitlab.com/acme/tools/demo.git").to_s.should eq("acme/tools/demo")
          Packager::Repository.resolve("https://github.com/acme/tools/demo.git").should be_nil
          Packager::Repository.resolve("https://tangled.org/acme.example/demo").should be_nil
        end
      end
    end

    it "rewrites a push URL as git does" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        config = File.join(root, "gitconfig")
        File.write(config, <<-CONFIG)
          [url "https://fetch.example.invalid/"]
            insteadOf = gh:
            insteadOf = only:
          [url "git@github.com:"]
            pushInsteadOf = gh:
          [url "git@github.com:Acme/"]
            pushInsteadOf = gh:acme/
          [url "git@example.invalid:"]
            pushInsteadOf = gh:acme/
          CONFIG
        with_environment(fake_gh(root).merge({"GIT_CONFIG_GLOBAL" => config})) do
          {
            "gh:other/demo.git"             => "git@github.com:other/demo.git",
            "gh:acme/demo.git"              => "git@github.com:Acme/demo.git",
            "only:acme/demo.git"            => "https://fetch.example.invalid/acme/demo.git",
            "https://github.com/a/demo.git" => "https://github.com/a/demo.git",
          }.each do |url, expected|
            git(project, "config", "remote.pushDefault", url)
            Packager::Git.push_url(project).should eq(expected)
          end
        end
      end
    end

    it "orders equally long rewrites by the first setting of their base" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        config = File.join(root, "gitconfig")
        File.write(config, <<-CONFIG)
          [url "https://c.example.invalid/"]
            insteadOf = foo:
          [url "https://a.example.invalid/"]
            pushInsteadOf = foo:
          [url "https://b.example.invalid/"]
            pushInsteadOf = gh:
          [url "https://c.example.invalid/"]
            pushInsteadOf = gh:
          [url "https://a.example.invalid/"]
            pushInsteadOf = gh:
          CONFIG
        with_environment(fake_gh(root).merge({"GIT_CONFIG_GLOBAL" => config})) do
          git(project, "config", "remote.pushDefault", "gh:o/r")
          Packager::Git.push_url(project).should eq("https://a.example.invalid/o/r")
        end
      end
    end

    it "finds the push remote of a branch that shares its name with a tag" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        with_environment(fake_gh(root)) do
          branch = git(project, "symbolic-ref", "--short", "HEAD")
          git(project, "tag", branch)
          git(project, "config", "branch.#{branch}.pushRemote", "https://github.com/fork/demo.git")
          Packager::Git.push_url(project).should eq("https://github.com/fork/demo.git")
        end
      end
    end

    it "uses the only remote whatever its name" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        with_environment(fake_gh(root)) do
          url = Packager::Git.push_url(project)
          git(project, "remote", "rename", "origin", "up")
          Packager::Git.push_url(project).should eq(url)
        end
      end
    end

    it "requires a commit and a remote that takes statuses" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}), "/srv/git/demo.git")
        environment = fake_gh(root)
        {
          ["--status"]                         => "--status requires --clean or --revision",
          ["--status", "--clean", "--dry-run"] => "--status cannot be combined with --list or --dry-run",
          ["--status", "--clean"]              => "--status requires a push remote on GitHub or gitlab.com",
        }.each do |options, message|
          status, _, errors = run_cli(["run", "test", project] + options, environment)
          status.should eq(1)
          errors.should contain(message)
        end
        gh_calls(root).should be_empty
      end
    end
  end

  describe "push hook" do
    it "installs a hook that hands git's input to Packager" do
      with_project do |root|
        project, commit = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        remote = File.join(root, "remote.git")
        git(root, "init", "--bare", "--quiet", remote)
        git(project, "remote", "set-url", "origin", remote)
        fake = File.join(root, "fake packager")
        File.write(fake, "#!/bin/sh\necho \"$*\" > '#{root}/hook.log'\ncat >> '#{root}/hook.log'\n")
        File.chmod(fake, 0o755)
        with_environment(fake_gh(root)) do
          2.times do
            output, errors = IO::Memory.new, IO::Memory.new
            cli = Packager::CLI.new(["hook", "install", "test", project, "--jobs", "2", "--status"], output, errors, IO::Memory.new, fake)
            cli.run.should eq(0)
            errors.to_s.should eq("")
            output.to_s.should contain("installed ")
          end
        end
        git(project, "push", "--quiet", "origin", "HEAD:refs/heads/main")
        lines = File.read_lines(File.join(root, "hook.log"))
        lines[0].should eq("hook pre-push --jobs 2 --status -- test . origin #{remote}")
        lines[1].should contain(" #{commit} refs/heads/main ")
      end
    end

    it "keeps hooks that it did not install" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        hook = File.join(project, ".git/hooks/pre-push")
        Dir.mkdir_p(File.dirname(hook))
        File.write(hook, "#!/bin/sh\n")
        status, _, errors = run_cli(["hook", "install", "test", project], fake_gh(root))
        status.should eq(1)
        errors.should contain("already exists")
        File.read(hook).should eq("#!/bin/sh\n")
      end
    end

    it "uninstalls only its own hook" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        hook = File.join(project, ".git/hooks/pre-push")
        environment = fake_gh(root)
        run_cli(["hook", "install", "test", project], environment)[0].should eq(0)
        File.exists?(hook).should be_true

        status, output, errors = run_cli(["hook", "uninstall", project], environment)
        errors.should eq("")
        status.should eq(0)
        output.should contain("removed ")
        File.exists?(hook).should be_false

        status, _, errors = run_cli(["hook", "uninstall", project], environment)
        status.should eq(1)
        errors.should contain("there is no hook to uninstall")

        File.write(hook, "#!/bin/sh\n")
        status, _, errors = run_cli(["hook", "uninstall", project], environment)
        status.should eq(1)
        errors.should contain("was not installed by Packager")
        File.read(hook).should eq("#!/bin/sh\n")
      end
    end

    it "keeps a hook that was changed after its installation" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        hook = File.join(project, ".git/hooks/pre-push")
        environment = fake_gh(root)
        run_cli(["hook", "install", "test", project], environment)[0].should eq(0)
        original = File.read(hook)
        {
          original.sub("\nexec ", "\n./my-own-check || exit 1\nexec "),
          original.sub("\nexec ", "\nexec env A=$(my-own-check) "),
          original + "my-own-check\n",
          "#!/bin/sh\nmy-lint || exit 1\n" + original.lchop("#!/bin/sh\n"),
        }.each do |content|
          File.write(hook, content)
          {["hook", "uninstall", project], ["hook", "install", "test", project]}.each do |arguments|
            status, _, errors = run_cli(arguments, environment)
            status.should eq(1)
            errors.should contain("was changed after its installation")
            File.read(hook).should eq(content)
          end
        end
      end
    end

    it "recognizes its own hook with unusual paths and options" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        with_environment(fake_gh(root)) do
          {"/opt/packager", "/opt/it's\nan \"odd\" $path/pack%ager", "/opt/päckager"}.each do |program|
            2.times { Packager::PushHook.install(project, "test", program, ["--config", "/a b/c.yml", "--jobs", "2"]) }
            File.exists?(Packager::PushHook.uninstall(project)).should be_false
          end
        end
      end
    end

    it "shows the installed hook" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        hook = File.join(project, ".git/hooks/pre-push")
        environment = fake_gh(root)
        show = -> do
          status, output, errors = run_cli(["hook", "show", project, "--json"], environment)
          errors.should eq("")
          status.should eq(0)
          JSON.parse(output)
        end

        show.call.raw.should be_nil
        run_cli(["hook", "show", project], environment)[1].should contain("no push hook is installed")

        run_cli(["hook", "install", "test", project, "--jobs", "2"], environment)[0].should eq(0)
        shown = show.call
        shown["path"].as_s.should eq(File.realpath(hook))
        shown["origin"].as_s.should eq("packager")
        shown["workflow"].as_s.should eq("test")
        shown["project"].as_s.should eq(File.realpath(project))
        run_cli(["hook", "show", project], environment)[1].should contain("runs      test")

        File.write(hook, File.read(hook) + "my-own-check\n")
        shown = show.call
        shown["origin"].as_s.should eq("changed")
        shown["workflow"].raw.should be_nil
        run_cli(["hook", "show", project], environment)[1].should contain("was changed after its installation")

        File.write(hook, "#!/bin/sh\n")
        show.call["origin"].as_s.should eq("foreign")
        run_cli(["hook", "show", project], environment)[1].should contain("was not installed by Packager")
      end
    end

    it "shows hooks with unusual paths and of projects in a subdirectory" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        nested = File.join(project, "sub dir")
        Dir.mkdir(nested)
        with_environment(fake_gh(root)) do
          Packager::PushHook.install(nested, "test", "/opt/it's\nan \"odd\" $path/pack%ager", ["--config", "--", "--jobs", "2"])
          {project, nested}.each do |directory|
            hook = Packager::PushHook.installed(directory).should_not be_nil
            hook.origin.packager?.should be_true
            hook.workflow.should eq("test")
            hook.project.should eq(File.realpath(nested))
          end
        end
      end
    end

    it "refuses hooks shared between repositories" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        shared = File.join(root, "shared")
        config = File.join(root, "gitconfig")
        File.write(config, "[core]\n\thooksPath = #{shared}\n")
        environment = fake_gh(root).merge({"GIT_CONFIG_GLOBAL" => config})
        status, _, errors = run_cli(["hook", "install", "test", project], environment)
        status.should eq(1)
        errors.should contain("core.hooksPath in the global git configuration")
        File.exists?(shared).should be_false
        status, _, errors = run_cli(["hook", "uninstall", project], environment)
        status.should eq(1)
        errors.should contain("core.hooksPath in the global git configuration")
      end
    end

    it "rejects an unknown workflow at installation" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        status, _, errors = run_cli(["hook", "install", "missing", project], fake_gh(root))
        status.should eq(1)
        errors.should contain("missing")
        File.exists?(File.join(project, ".git/hooks/pre-push")).should be_false
      end
    end

    it "lists the pushed refs and skips deletions" do
      with_project do |root|
        project, commit = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        git(project, "tag", "-a", "v1", "-m", "v1")
        tag = git(project, "rev-parse", "refs/tags/v1")
        tag.should_not eq(commit)
        zero = "0" * 40
        input = IO::Memory.new(<<-INPUT)
          refs/heads/main #{commit} refs/heads/main #{zero}
          refs/tags/v1 #{tag} refs/tags/v1 #{zero}
          (delete) #{zero} refs/heads/old #{commit}
          INPUT
        Packager::PushHook.updates(project, input).should eq([
          Packager::PushHook::Update.new("refs/heads/main", commit, commit),
          Packager::PushHook::Update.new("refs/tags/v1", tag, commit),
        ])
        expect_raises(Packager::Error, "unexpected pre-push input") do
          Packager::PushHook.updates(project, IO::Memory.new("nonsense\n"))
        end
      end
    end

    it "does not pass a commit it cannot read" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        input = IO::Memory.new("refs/heads/main #{"1" * 40} refs/heads/main #{"0" * 40}\n")
        expect_raises(Packager::Error, "Not a valid object name") do
          Packager::PushHook.updates(project, input)
        end
      end
    end

    it "tests a project that is missing from the working tree" do
      with_project do |root|
        project, _ = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        nested = File.join(project, "nested")
        Dir.mkdir_p(nested)
        create_workflow_project(nested, %(test: {steps: [{run: ["false"]}]}))
        commit = commit_all(project)
        FileUtils.rm_rf(nested)
        with_environment(fake_gh(root)) do
          input = IO::Memory.new("refs/heads/main #{commit} refs/heads/main #{"0" * 40}\n")
          args = ["hook", "pre-push", "--", "test", nested, "origin", "git@github.com:acme/demo.git"]
          Packager::CLI.new(args, IO::Memory.new, IO::Memory.new, input, "/bin/false").run.should eq(1)
        end
      end
    end

    it "tests the pushed commit instead of the working tree" do
      with_project do |root|
        project, good = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        create_workflow_project(project, %(test: {steps: [{run: ["false"]}]}))
        bad = commit_all(project)
        zero = "0" * 40
        with_environment(fake_gh(root)) do
          {good => 0, bad => 1}.each do |commit, expected|
            input = IO::Memory.new("refs/heads/main #{commit} refs/heads/main #{zero}\n")
            output, errors = IO::Memory.new, IO::Memory.new
            args = ["hook", "pre-push", "--", "test", project, "origin", "git@github.com:acme/demo.git"]
            Packager::CLI.new(args, output, errors, input, "/bin/false").run.should eq(expected)
            output.to_s.should eq("")
            errors.to_s.should contain("running test for #{commit[0, 12]}")
          end
        end
        git(project, "worktree", "list").lines.size.should eq(1)
        gh_calls(root).should be_empty
      end
    end

    it "starts the status report only after a passed gate" do
      with_project do |root|
        project, good = status_project(root, %(test: {steps: [{run: ["true"]}]}))
        create_workflow_project(project, %(test: {steps: [{run: ["false"]}]}))
        bad = commit_all(project)
        fake = File.join(root, "packager")
        log = File.join(root, "report.log")
        File.write(fake, "#!/bin/sh\necho \"$*\" >> '#{log}'\n")
        File.chmod(fake, 0o755)
        with_environment(fake_gh(root)) do
          {bad => 1, good => 0}.each do |commit, expected|
            input = IO::Memory.new("refs/heads/main #{commit} refs/heads/main #{"0" * 40}\n")
            args = ["hook", "pre-push", "--status", "--", "test", project, "origin", "git@github.com:acme/demo.git"]
            Packager::CLI.new(args, IO::Memory.new, IO::Memory.new, input, fake).run.should eq(expected)
          end
        end
        eventually { File.exists?(log) && File.read(log).ends_with?('\n') }.should be_true
        lines = File.read_lines(log)
        lines.size.should eq(1)
        lines[0].should start_with("hook report -- github.com acme demo test #{good} Passed in ")
      end
    end

    it "reports every commit" do
      with_project do |root|
        commits = ["a" * 40, "b" * 40]
        args = ["hook", "report", "--", "github.com", "acme", "demo", "test"] + commits.flat_map { |commit| [commit, "Passed in 1s"] }
        status, _, errors = run_cli(args, fake_gh(root))
        errors.should eq("")
        status.should eq(0)
        calls = gh_calls(root)
        calls.size.should eq(2)
        calls.zip(commits) do |call, commit|
          call.should contain("statuses/#{commit} ")
          call.should contain("state=success")
        end
      end
    end
  end
end
