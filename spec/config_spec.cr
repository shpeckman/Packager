require "./spec_helper"

# A committed project and a user whose configuration directory is empty.
private class ConfiguredProject
  getter root : String
  getter path : String
  getter environment : Hash(String, String)

  def initialize(@root : String)
    @path = File.join(File.realpath(@root), "demo")
    Dir.mkdir_p(@path)
    create_workflow_project(@path, %(test: {steps: [{run: ["true"]}]}))
    commit_all(@path)
    fake_command(@root, "podman", "exit 0")
    @environment = fake_command(@root, "gh", "exit 0").merge({"XDG_CONFIG_HOME" => File.join(@root, "config")})
  end

  def config_path : String
    File.join(@root, "config/packager/config.yml")
  end

  def configure(yaml : String) : Nil
    Dir.mkdir_p(File.dirname(config_path))
    File.write(config_path, yaml)
  end

  def cli(*arguments : String) : {Int32, String, String}
    run_cli(arguments.to_a, @environment)
  end

  def hook(name : String) : String
    File.join(@path, ".git/hooks", name)
  end

  # Returns the calls of `gh`, the program that sets commit statuses.
  def status_calls : String
    log = File.join(@root, "gh.log")
    File.exists?(log) ? File.read(log) : ""
  end
end

private def with_configured_project(& : ConfiguredProject ->)
  with_project { |root| yield ConfiguredProject.new(root) }
end

describe "user configuration" do
  it "uses the defaults without a file and with an empty one" do
    with_configured_project do |project|
      [nil, "", "# run:\n#   jobs: 4\n"].each do |yaml|
        project.configure(yaml) if yaml
        status, output, errors = project.cli("config")
        errors.should be_empty
        status.should eq 0
        output.should contain project.config_path
      end
    end
  end

  it "names the file and the field of an invalid value" do
    with_configured_project do |project|
      {"run: {jbos: 2}" => "jbos", "run: {jobs: 0}" => "/run/jobs", "runner: {interval: soon}" => "/runner/interval", "init: {formats: [rar]}" => "/init/formats", "pre_commit: [make]" => "/pre_commit"}.each do |yaml, field|
        project.configure(yaml)
        status, _, errors = project.cli("config")
        status.should_not eq 0
        errors.should contain project.config_path
        errors.should contain field
      end
    end
  end

  it "does not affect commands that need no configuration" do
    with_configured_project do |project|
      project.configure("run: [")
      project.cli("check", project.path)[0].should eq 0
      project.cli("--help")[0].should eq 0
      project.cli("run", "test", project.path)[0].should_not eq 0
    end
  end

  it "prints a JSON schema" do
    status, output, _ = run_cli(["config", "--schema"])
    status.should eq 0
    JSON.parse(output)["properties"]["pre_commit"]?.should_not be_nil
  end

  it "ignores the container and the status for runs in the project directory" do
    with_configured_project do |project|
      project.configure("run: {jobs: 2, container: example.invalid/image, status: true}")
      status, _, errors = project.cli("run", "test", project.path)
      errors.should_not contain "container"
      status.should eq 0
      project.cli("run", "test", project.path, "--dry-run")[0].should eq 0
      project.status_calls.should be_empty
    end
  end

  it "uses the configured container for clean runs only" do
    with_configured_project do |project|
      project.configure("run: {container: example.invalid/image}")
      log = File.join(project.root, "podman.log")
      project.cli("run", "test", project.path)[0].should eq 0
      project.cli("run", "test", project.path, "--clean", "--no-container")[0].should eq 0
      File.exists?(log).should be_false
      project.cli("run", "test", project.path, "--clean")
      File.read(log).should contain "example.invalid/image"
    end
  end

  it "sets a configured status only where the remote supports it" do
    with_configured_project do |project|
      project.configure("run: {status: true}")
      project.cli("run", "test", project.path, "--clean")[0].should eq 0
      project.status_calls.should be_empty
      project.cli("run", "test", project.path, "--clean", "--status")[0].should_not eq 0

      git(project.path, "remote", "add", "origin", "https://github.com/example/demo.git")
      project.cli("run", "test", project.path, "--clean", "--no-status")[0].should eq 0
      project.cli("run", "test", project.path, "--clean", "--dry-run")[0].should eq 0
      project.status_calls.should be_empty
      project.cli("run", "test", project.path, "--clean")
      project.status_calls.should_not be_empty
    end
  end

  it "stores the settings in a push hook, where options win" do
    with_configured_project do |project|
      project.configure("run: {jobs: 4, container: example.invalid/image}")
      project.cli("hook", "install", "test", project.path)[0].should eq 0
      hook = File.read(project.hook("pre-push"))
      hook.should match /--jobs\W+4/
      hook.should contain "example.invalid/image"

      project.configure("run: {jobs: 8}")
      File.read(project.hook("pre-push")).should eq hook

      project.cli("hook", "install", "test", project.path, "--jobs", "1", "--no-container")[0].should eq 0
      hook = File.read(project.hook("pre-push"))
      hook.should_not contain "--jobs"
      hook.should_not contain "--container"
    end
  end

  it "selects the configured formats for a new manifest" do
    with_configured_project do |project|
      project.configure("init: {formats: [tar.gz, run]}")
      target = File.join(project.root, "new")
      project.cli("init", target, "--no-interactive")[0].should eq 0
      Packager::Manifest.from_json(File.read(File.join(target, "packager.json"))).formats.should eq ["tar.gz", "run"]
    end
  end
end

describe "pre-commit hook" do
  it "runs the configured commands in order and stops at a failure" do
    with_configured_project do |project|
      project.configure(%(pre_commit:\n  - [sh, -c, "pwd > first"]\n  - [sh, -c, "exit 7"]\n  - [touch, third]\n))
      nested = File.join(project.path, "nested")
      Dir.mkdir_p(nested)
      Dir.cd(nested) { project.cli("hook", "pre-commit")[0].should eq 7 }
      File.read(File.join(project.path, "first")).strip.should eq project.path
      File.exists?(File.join(project.path, "third")).should be_false
    end
  end

  it "accepts every commit without configured commands" do
    with_configured_project do |project|
      Dir.cd(project.path) { project.cli("hook", "pre-commit")[0].should eq 0 }
    end
  end

  it "gives the commands the index of the commit" do
    with_configured_project do |project|
      project.configure(%(pre_commit: [[sh, -c, 'echo "$GIT_INDEX_FILE" > index']]))
      environment = project.environment.merge({"GIT_INDEX_FILE" => "/example/index"})
      Packager::PreCommitHook.install(project.path, "packager")
      with_environment(environment) do
        commands = Packager::UserConfig.load.pre_commit
        Packager::PreCommitHook.run(project.path, commands, Packager::Cancellation.new, IO::Memory.new).should eq 0
      end
      File.read(File.join(project.path, "index")).strip.should eq "/example/index"
    end
  end

  it "sees what `git commit -a` and `git commit PATH` commit" do
    with_configured_project do |project|
      seen = File.join(project.root, "seen")
      program = File.join(project.root, "packager")
      File.write(program, "#!/bin/sh\necho \"$*\" > '#{seen}'\ngit diff --cached --name-only >> '#{seen}'\n")
      File.chmod(program, 0o755)
      Packager::PreCommitHook.install(project.path, program)
      ["--all", "README.md"].each_with_index do |arguments, index|
        File.write(File.join(project.path, "README.md"), "change #{index}\n")
        git(project.path, "commit", "--quiet", "--message", "change", arguments)
        File.read(seen).should eq "hook pre-commit\nREADME.md\n"
      end
    end
  end

  it "is installed and removed apart from the push hook" do
    with_configured_project do |project|
      project.cli("hook", "install", "test", project.path)[0].should eq 0
      project.cli("hook", "install", "--pre-commit", project.path)[0].should eq 0
      project.cli("hook", "show", project.path)[1].should contain project.hook("pre-commit")
      project.cli("hook", "uninstall", "--pre-commit", project.path)[0].should eq 0
      File.exists?(project.hook("pre-commit")).should be_false
      File.exists?(project.hook("pre-push")).should be_true
    end
  end

  it "leaves the hook of another program alone and tells how to extend it" do
    with_configured_project do |project|
      foreign = "#!/bin/sh\nexit 0\n"
      Dir.mkdir_p(File.dirname(project.hook("pre-commit")))
      File.write(project.hook("pre-commit"), foreign)
      status, _, errors = project.cli("hook", "install", "--pre-commit", project.path)
      status.should_not eq 0
      errors.should contain "hook pre-commit || exit $?"
      project.cli("hook", "uninstall", "--pre-commit", project.path)[0].should_not eq 0
      File.read(project.hook("pre-commit")).should eq foreign
    end
  end
end

describe "user configuration as JSON" do
  it "prints the built-in defaults without a file" do
    with_configured_project do |project|
      File.delete?(project.config_path)
      status, output, error = project.cli("config", "--json")
      error.should be_empty
      status.should eq(0)
      config = JSON.parse(output)
      config["path"].should eq(project.config_path.to_s)
      config["exists"].should eq(false)
      config["run"].should eq(JSON.parse(%({"jobs": 1, "container": null, "status": false})))
      config["runner"]["interval"].should eq(60)
      config["init"]["formats"].should eq(JSON.parse(%(["tar.gz", "zip", "run"])))
      config["pre_commit"].should eq(JSON.parse("[]"))
    end
  end

  it "prints the configured values, the interval in seconds" do
    with_configured_project do |project|
      project.configure("run: {jobs: 4, status: true}\nrunner: {interval: 5m}\npre_commit: [[make, format]]\n")
      status, output, _ = project.cli("config", "--json")
      status.should eq(0)
      config = JSON.parse(output)
      config["exists"].should eq(true)
      config["run"].should eq(JSON.parse(%({"jobs": 4, "container": null, "status": true})))
      config["runner"]["interval"].should eq(300)
      config["pre_commit"].should eq(JSON.parse(%([["make", "format"]])))
    end
  end

  it "tells who wrote the pre-commit hook and leaves the push hook output alone" do
    with_configured_project do |project|
      show = -> { JSON.parse(project.cli("hook", "show", project.path.to_s, "--pre-commit", "--json")[1]) }
      show.call.raw.should be_nil
      project.cli("hook", "install", "--pre-commit", project.path.to_s)[0].should eq(0)
      show.call["origin"].should eq("packager")
      show.call["path"].as_s.should end_with("hooks/pre-commit")
      JSON.parse(project.cli("hook", "show", project.path.to_s, "--json")[1]).raw.should be_nil
      File.write(project.hook("pre-commit"), "#!/bin/sh\nexit 0\n")
      show.call["origin"].should eq("foreign")
    end
  end
end
