require "./spec_helper"

private IMAGE = "docker.io/library/debian:stable-slim"

# The specs with a real container need podman and the image; nothing is downloaded for them.
private CONTAINERS = begin
  Process.run("podman", ["image", "exists", IMAGE]).success?
rescue IO::Error
  false
end

# Reports a missing image, a failed pull and a failed step when told to, and keeps the variables it was given.
private PODMAN = <<-'SH'
  case "$1" in
    image) test ! -e "$0.missing"; exit $? ;;
    pull) test ! -e "$0.offline"; exit $? ;;
    run)
      while test $# -gt 0; do
        case "$1" in
          --env-file) cat "$2" >> "$0.env"; stat -c %a "$2" > "$0.mode" ;;
          --workdir) mkdir -p "$2/lib" ;;
        esac
        shift
      done
      test ! -e "$0.broken" ;;
  esac
  SH

# Stands in for Packager, whose own libraries an image may lack.
private EXECUTABLE = <<-'SH'
  #!/bin/sh
  echo "$0 got $*"
  SH

private SYSTEMCTL = <<-'SH'
  if test "$2" = show; then echo ActiveState=active; fi
  SH

# A committed project beside the scratch data, with every checkout below `root/tmp`.
private class ContainerProject
  getter root : String
  getter path : String
  getter environment : Hash(String, String)

  def initialize(root : String, workflows : String)
    @root = File.realpath(root)
    @path = File.join(@root, "demo")
    temporary = File.join(@root, "tmp")
    Dir.mkdir_p(@path)
    Dir.mkdir_p(temporary)
    create_workflow_project(@path, workflows)
    File.write(File.join(@path, "lock"), "1\n")
    commit_all(@path)
    @environment = {
      "TMPDIR"            => temporary,
      "XDG_CACHE_HOME"    => File.join(@root, "cache"),
      "XDG_CONFIG_HOME"   => File.join(@root, "config"),
      "XDG_STATE_HOME"    => File.join(@root, "state"),
      "GIT_CONFIG_GLOBAL" => "/dev/null",
      "GIT_CONFIG_SYSTEM" => "/dev/null",
    }
  end

  # Puts a fake podman in front of the real one.
  def fake_podman : Nil
    environment.merge!(fake_command(root, "podman", PODMAN))
  end

  # Makes the fake podman behave as `missing`, `offline` or `broken`.
  def podman_is(state : String) : Nil
    File.touch(File.join(root, "fake-bin/podman.#{state}"))
  end

  def fake_file(name : String) : String
    File.read(File.join(root, "fake-bin/podman.#{name}"))
  end

  def calls : Array(String)
    log = File.join(root, "podman.log")
    File.exists?(log) ? File.read_lines(log) : [] of String
  end

  def cli(*arguments) : {Int32, String, String}
    run_cli(arguments.to_a, environment)
  end

  def run(image = IMAGE) : {Int32, String, String}
    cli("run", "test", path, "--clean", "--container", image)
  end

  # Runs the workflow with a script in place of the packager executable.
  def run_with_script : {Int32, String, String}
    script = File.join(root, "packager-script")
    File.write(script, EXECUTABLE)
    File.chmod(script, 0o755)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = 0
    with_environment(environment.merge({"GITHUB_ACTIONS" => "false", "GITLAB_CI" => "false"})) do
      arguments = ["run", "test", path, "--clean", "--container", IMAGE]
      status = Packager::CLI.new(arguments, output, errors, IO::Memory.new, script).run
    end
    {status, output.to_s, errors.to_s}
  end

  def leftovers : Array(String)
    Dir.children(environment["TMPDIR"])
  end
end

private def with_container_project(workflows : String, & : ContainerProject ->)
  with_project { |root| yield ContainerProject.new(root, workflows) }
end

private def with_fake_podman(workflows = %(test: {steps: [{run: [make, all]}]}), &)
  with_container_project(workflows) do |project|
    project.fake_podman
    yield project
  end
end

private def it_in_container(description : String, &block : ->)
  CONTAINERS ? it(description, &block) : pending("#{description} (needs podman and #{IMAGE})")
end

# Returns the containers of this process that still exist.
private def containers : String
  output = IO::Memory.new
  Process.run("podman", ["ps", "--all", "--quiet", "--filter", "name=packager-#{Process.pid}-"], output: output)
  output.to_s
end

describe "--container" do
  describe "podman" do
    it "runs a step in a new container that sees only the checkout" do
      with_fake_podman do |project|
        status, _, errors = project.run
        errors.should_not contain("could not")
        status.should eq(0)
        project.calls.first.should eq("image exists #{IMAGE}")
        call = project.calls.find!(&.starts_with?("run "))
        call.should match(/\Arun --rm --init --name packager-#{Process.pid}-[0-9a-f]{16} --pull never --log-driver none --user 0:0 --entrypoint= /)
        call.should end_with(" #{IMAGE} make all")
        tree = call.match!(/--workdir (\S+)/)[1]
        tree.should start_with(project.environment["TMPDIR"])
        call.should contain(%("source=#{tree}","target=#{tree}",relabel=shared))
        call.should match(/source=#{Regex.escape(tree)}\/\.git"\S*,readonly/)
        call.should_not contain(project.path)
        project.leftovers.should be_empty
      end
    end

    it "pulls the image only when it is missing" do
      with_fake_podman do |project|
        project.run[0].should eq(0)
        project.calls.any?(&.starts_with?("pull")).should be_false
        project.podman_is("missing")
        project.run[0].should eq(0)
        project.calls.should contain("pull --quiet #{IMAGE}")
      end
    end

    it "runs no step when the image cannot be pulled" do
      with_fake_podman do |project|
        project.podman_is("missing")
        project.podman_is("offline")
        project.run[0].should eq(1)
        project.calls.any?(&.starts_with?("run ")).should be_false
      end
    end

    it "fails when podman is not installed" do
      with_fake_podman do |project|
        tools = File.join(project.root, "tools")
        Dir.mkdir(tools)
        {"git", "sh"}.each { |name| File.symlink(Process.find_executable(name).not_nil!, File.join(tools, name)) }
        project.environment["PATH"] = tools
        status, _, errors = project.run
        status.should eq(1)
        errors.should contain("the podman program was not found")
      end
    end

    it "removes the container of a failed step" do
      with_fake_podman do |project|
        project.podman_is("broken")
        project.run[0].should eq(1)
        name = project.calls.find!(&.starts_with?("run ")).match!(/--name (\S+)/)[1]
        project.calls.should contain("rm --force --time 0 --ignore #{name}")
      end
    end

    it "keeps the values of variables out of the arguments" do
      with_fake_podman(%(test: {secrets: [TOKEN, KEY], env: {MODE: fast}, steps: [{run: [make]}]})) do |project|
        project.environment.merge!({"TOKEN" => "hunter2", "KEY" => "first\nsecond", "HOST_ONLY" => "host"})
        project.run[0].should eq(0)
        lines = project.fake_file("env").lines
        lines.should contain("TOKEN=hunter2")
        lines.should contain("MODE=fast")
        lines.any?(&.starts_with?("HOST_ONLY")).should be_false
        project.fake_file("mode").should eq("600\n")
        log = project.calls.join('\n')
        log.should contain("--env KEY ")
        log.should_not contain("hunter2")
        log.should_not contain("second")
      end
    end

    it "passes stored secrets without showing them in the arguments" do
      with_fake_podman(%(test: {secrets: [TOKEN, KEY], steps: [{run: [make]}]})) do |project|
        with_environment(project.environment) do
          store = Packager::SecretStore.new(project.path)
          store.set("TOKEN", "hunter2")
          store.set("KEY", "first\nsecond")
          store.set("OTHER", "undeclared")
        end
        status, output, errors = project.run
        errors.should_not contain("not set")
        status.should eq(0)
        project.fake_file("env").should contain("TOKEN=hunter2")
        project.fake_file("env").should_not contain("undeclared")
        log = project.calls.join('\n')
        log.should contain("--env KEY ")
        (log + output + errors).should_not match(/hunter2|second|undeclared/)
      end
    end

    it "keeps a cache for each image" do
      with_fake_podman(%(test: {cache: {directories: [lib], key: [lock]}, steps: [{run: [make]}]})) do |project|
        {"one" => "nothing stored", "two" => "nothing stored"}.each do |image, message|
          _, output, errors = project.run(image)
          (output + errors).should contain(message)
        end
        _, output, errors = project.run("one")
        (output + errors).should contain("cache: restored")
      end
    end

    it "mounts packager only for workflows with a packager step" do
      with_fake_podman(%(test: {steps: [{run: [packager, list, --json]}]})) do |project|
        project.run_with_script[0].should eq(0)
        call = project.calls.find!(&.starts_with?("run "))
        call.should match(/"target=\/usr\/local\/bin\/packager",readonly/)
        call.should_not contain(File.join(project.root, "packager-script"))
        call.should end_with(" #{IMAGE} /usr/local/bin/packager list --json")
      end
      with_fake_podman do |project|
        project.run_with_script[0].should eq(0)
        project.calls.join('\n').should_not contain("/usr/local/bin/packager")
      end
    end
  end

  describe "options" do
    it "requires a checkout" do
      with_fake_podman do |project|
        [%w[run test], %w[timer install test --schedule daily]].each do |arguments|
          status, _, errors = run_cli(arguments + [project.path, "--container", IMAGE], project.environment)
          status.should_not eq(0)
          errors.should contain("--container requires --clean or --revision")
        end
        project.calls.should be_empty
      end
    end

    it "requires the name of an image" do
      with_fake_podman do |project|
        {"", "--privileged"}.each do |image|
          status, _, errors = project.cli("run", "test", project.path, "--clean", "--container=#{image}")
          status.should_not eq(0)
          errors.should contain("--container")
        end
        project.calls.should be_empty
      end
    end

    it "does not need podman to show what would run" do
      with_fake_podman do |project|
        project.cli("run", "test", project.path, "--clean", "--container", IMAGE, "--dry-run")[0].should eq(0)
        project.calls.should be_empty
      end
    end

    it "is kept by an installed runner, timer and push hook, which pull the image" do
      with_fake_podman do |project|
        remote = File.join(project.root, "remote.git")
        git(project.root, "init", "--bare", "--quiet", remote)
        git(project.path, "remote", "add", "origin", remote)
        git(project.path, "push", "--quiet", "origin", "HEAD:refs/heads/main")
        project.environment.merge!(fake_command(project.root, "systemctl", SYSTEMCTL))
        project.podman_is("missing")
        installed = [
          %w[runner install test --branch main],
          %w[timer install test --schedule daily --clean],
          %w[hook install test],
        ]
        installed.each_with_index(1) do |arguments, count|
          status, _, errors = run_cli(arguments + [project.path, "--container", IMAGE], project.environment)
          errors.should_not contain("error")
          status.should eq(0)
          project.calls.count("pull --quiet #{IMAGE}").should eq(count)
        end
        services = Dir.glob(File.join(project.root, "config/systemd/user/*.service"))
        services.size.should eq(2)
        files = services << File.join(project.path, ".git/hooks/pre-push")
        files.each { |file| File.read(file).should match(/--container\W+#{Regex.escape(IMAGE)}/) }
      end
    end
  end

  describe "a real container" do
    it_in_container "keeps steps away from the host and from the repository" do
      with_container_project(<<-'YAML') do |project|
        test:
          steps:
            - run: [sh, -c, 'test -e README.md && touch made']
            - run: [test, -e, made]
            - run: [sh, -c, 'test -s .git && ! echo x >> .git && ! rm -f .git']
            - run: [sh, -c, 'test -z "$HOST_ONLY" && test ! -e /home/* && test "$(id -u)" = 0']
        YAML
        project.environment["HOST_ONLY"] = "host"
        status, output, errors = project.run
        fail(output + errors) unless status == 0
        File.exists?(File.join(project.path, "made")).should be_false
        project.leftovers.should be_empty
        containers.should eq("")
      end
    end

    it_in_container "passes exported variables and masked secrets to later steps" do
      with_container_project(<<-'YAML') do |project|
        test:
          secrets: [TOKEN, KEY]
          steps:
            - run: [sh, -c, 'echo "MODE=exported" >> "$PACKAGER_ENV"']
            - run: [sh, -c, 'test "$MODE" = exported && test "$(echo "$KEY" | wc -l)" = 2 && echo "token $TOKEN"']
        YAML
        project.environment.merge!({"TOKEN" => "hunter2", "KEY" => "first\nsecond"})
        status, output, errors = project.run
        fail(output + errors) unless status == 0
        (output + errors).should contain("token ***")
        (output + errors).should_not contain("hunter2")
      end
    end

    it_in_container "runs packager, which steps cannot change" do
      with_container_project(<<-'YAML') do |project|
        test:
          steps:
            - run: [packager, list, --json]
            - run: [sh, -c, '! echo x >> /usr/local/bin/packager']
        YAML
        status, output, errors = project.run_with_script
        fail(output + errors) unless status == 0
        (output + errors).should contain("/usr/local/bin/packager got list --json")
        File.read(File.join(project.root, "packager-script")).should eq(EXECUTABLE)
      end
    end

    it_in_container "removes files of other users" do
      with_container_project(<<-'YAML') do |project|
        test:
          steps:
            - run: [sh, -c, 'mkdir -p kept/deep && touch kept/deep/file && chown -R 5:5 kept && chmod 700 kept']
        YAML
        status, output, errors = project.run
        fail(output + errors) unless status == 0
        errors.should_not contain("could not")
        project.leftovers.should be_empty
      end
    end

    it_in_container "stops the container of a step that takes too long" do
      with_container_project(%(test: {steps: [{run: [sh, -c, "trap '' TERM; sleep 60"], timeout: 1}]})) do |project|
        status, output, errors = project.run
        status.should eq(1)
        (output + errors).should contain("timed out")
        containers.should eq("")
        project.leftovers.should be_empty
      end
    end

    it_in_container "stops the container when the run is cancelled" do
      with_container_project(%(test: {steps: [{run: [sh, -c, "touch started; sleep 60"]}]})) do |project|
        with_environment(project.environment) do
          Packager::CleanCheckout.open(project.path, "HEAD") do |checkout|
            cancellation = Packager::Cancellation.new
            spawn do
              eventually(20.seconds) { File.exists?(File.join(checkout.project, "started")) }
              cancellation.cancel(Signal::TERM)
            end
            runner = Packager::WorkflowRunner.new(
              checkout.project, Packager::Builder.new(checkout.project).manifest, IO::Memory.new, IO::Memory.new,
              cancellation: cancellation,
              container: Packager::Container.new(IMAGE, checkout.tree),
            )
            expect_raises(Packager::Interrupted) { runner.run("test") }
            File.exists?(File.join(checkout.project, "started")).should be_true
          end
        end
        containers.should eq("")
        project.leftovers.should be_empty
      end
    end
  end
end

describe "pushed refs in containers" do
  it "passes the ref to the container" do
    with_fake_podman("test:\n  steps:\n    - run: [\"true\"]\n") do |project|
      File.write(File.join(project.path, "packager.yml"),
        "pushes:\n  - refs: [refs/heads/main]\n    workflows: [test]\n", mode: "a")
      commit = commit_all(project.path)
      executable = File.join(project.root, "packager")
      File.write(executable, EXECUTABLE)
      File.chmod(executable, 0o755)
      errors = IO::Memory.new
      with_environment(project.environment) do
        input = IO::Memory.new("HEAD #{commit} refs/heads/main #{"0" * 40}\n")
        Packager::CLI.new(["hook", "pre-push", "--container", IMAGE, project.path, "origin", "unused"],
          IO::Memory.new, errors, input, executable).run.should eq(0), errors.to_s
      end
      project.fake_file("env").lines.should contain("PACKAGER_REF=refs/heads/main")
    end
  end
end
