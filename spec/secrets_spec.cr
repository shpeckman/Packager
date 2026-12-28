require "./spec_helper"

# Made-up values; specs search all output for them.
private TOKEN = "fake-token-value"
private KEY   = "fake-key-line-1\nfake-key-line-2"

# A project with its own user configuration.
private record SecretProject, root : String, home : String do
  def cli(*args : String, rest = [] of String, input : String = "", environment = {} of String => String) : {Int32, String, String}
    output = IO::Memory.new
    errors = IO::Memory.new
    status = 0
    values = {"XDG_CONFIG_HOME" => home, "GITHUB_ACTIONS" => "false", "GITLAB_CI" => "false"}.merge(environment)
    with_environment(values) do
      status = Packager::CLI.new(args.to_a + rest, output, errors, IO::Memory.new(input)).run
    end
    {status, output.to_s, errors.to_s}
  end

  def store(name : String, value : String) : Nil
    status, _, errors = cli("secret", "set", name, root, input: value)
    fail errors unless status == 0
  end

  def file : String
    File.join(home, "packager", "secrets.json")
  end

  def configure(yaml : String) : Nil
    Dir.mkdir_p(File.join(home, "packager"))
    File.write(File.join(home, "packager", "config.yml"), yaml)
  end
end

private def with_secret_project(manifest : String, & : SecretProject ->) : Nil
  with_project do |directory|
    root = File.join(directory, "project")
    Dir.mkdir_p(root)
    File.write(File.join(root, "README.md"), "demo\n")
    File.write(File.join(root, "packager.yml"), "name: demo\nversion: 1.2.0\nformats: [tar.gz]\nfiles: [README.md]\n#{manifest}")
    yield SecretProject.new(root, File.join(directory, "config"))
  end
end

private WORKFLOWS = <<-YAML
  workflows:
    publish:
      secrets: [DEMO_TOKEN]
      steps:
        - run: [sh, -c, 'echo "token $DEMO_TOKEN"; test "$DEMO_TOKEN" = fake-token-value']
    plain:
      steps:
        - run: [sh, -c, 'test -z "$DEMO_TOKEN"']
    both:
      needs: [publish, plain]
      steps:
        - run: ["true"]

  YAML

private PACKAGE = <<-YAML
  package: { release: true, secrets: [DEMO_KEY] }
  actions:
    pre-packaging:
      - [sh, -c, 'touch started; echo "pre $DEMO_KEY"; test -n "$DEMO_KEY"']
    post-packaging:
      - [sh, -c, 'echo "post $DEMO_KEY"; test -n "$DEMO_KEY"']

  YAML

private RELEASE = %(package: { command: [sh, -c, 'echo "args:$*"; echo "key $DEMO_KEY"', release] }\n)

describe "stored secrets" do
  it "keeps values in a private file and shows only names" do
    with_secret_project(WORKFLOWS) do |project|
      status, output, errors = project.cli("secret", "set", "DEMO_TOKEN", project.root, input: "#{TOKEN}\n")
      status.should eq(0)
      (output + errors).should_not contain(TOKEN)
      File.info(project.file).permissions.value.should eq(0o600)

      _, listed, _ = project.cli("secret", "list", project.root, "--json")
      JSON.parse(listed)["names"].should eq(["DEMO_TOKEN"])
      listed.should_not contain(TOKEN)
      project.cli("config", "--json")[1].should_not contain(TOKEN)
    end
  end

  it "passes a secret only to the workflow that declares it and masks it" do
    with_secret_project(WORKFLOWS) do |project|
      project.store("DEMO_TOKEN", TOKEN)
      status, output, errors = project.cli("run", "both", project.root)
      errors.should eq("")
      status.should eq(0)
      output.should contain("token ***")
      output.should_not contain(TOKEN)
    end
  end

  it "finds the secrets of the project in a clean checkout" do
    with_secret_project(WORKFLOWS) do |project|
      commit_all(project.root)
      project.store("DEMO_TOKEN", TOKEN)
      status, output, errors = project.cli("run", "publish", project.root, "--clean")
      errors.should eq("")
      status.should eq(0)
      output.should_not contain(TOKEN)
    end
  end

  it "prefers a variable of the environment" do
    with_secret_project(WORKFLOWS) do |project|
      project.store("DEMO_TOKEN", "outdated-value")
      project.cli("run", "publish", project.root, environment: {"DEMO_TOKEN" => TOKEN})[0].should eq(0)
    end
  end

  it "does not give them to another project" do
    with_secret_project(WORKFLOWS) do |project|
      project.store("DEMO_TOKEN", TOKEN)
      other = File.join(File.dirname(project.root), "other")
      FileUtils.cp_r(project.root, other)
      status, _, errors = project.cli("run", "publish", other)
      status.should eq(1)
      errors.should contain("secrets not set: DEMO_TOKEN")
    end
  end

  it "removes a secret" do
    with_secret_project(WORKFLOWS) do |project|
      project.store("DEMO_TOKEN", TOKEN)
      project.cli("secret", "unset", "DEMO_TOKEN", project.root)[0].should eq(0)
      File.read(project.file).should_not contain(TOKEN)
      status, _, errors = project.cli("secret", "unset", "DEMO_TOKEN", project.root)
      status.should eq(1)
      errors.should contain("there is no stored secret DEMO_TOKEN")
    end
  end

  it "refuses empty values and invalid or reserved names" do
    with_secret_project(WORKFLOWS) do |project|
      {"DEMO_TOKEN" => "\n", "" => TOKEN, "PACKAGER_KEY" => TOKEN}.each do |name, value|
        status, _, errors = project.cli("secret", "set", name, project.root, input: value)
        status.should eq(1)
        errors.should_not contain(TOKEN)
      end
      File.exists?(project.file).should be_false
    end
  end

  it "does not repeat a value that was given as an argument" do
    with_secret_project(WORKFLOWS) do |project|
      [["DEMO_TOKEN=#{TOKEN}"], ["DEMO_TOKEN", TOKEN], ["DEMO_TOKEN", "--#{TOKEN}"]].each do |arguments|
        status, output, errors = project.cli("secret", "set", *{arguments[0], arguments[1]? || project.root})
        status.should eq(1)
        (output + errors).should_not contain(TOKEN)
      end
    end
  end

  it "refuses a file that others can access, and quotes no broken one" do
    with_secret_project(WORKFLOWS) do |project|
      project.store("DEMO_TOKEN", TOKEN)
      File.chmod(project.file, 0o640)
      project.cli("run", "publish", project.root)[2].should contain("chmod 600")

      File.write(project.file, %({"#{TOKEN}))
      File.chmod(project.file, 0o600)
      status, _, errors = project.cli("secret", "list", project.root)
      status.should eq(1)
      errors.should contain("invalid secrets file")
      errors.should_not contain(TOKEN)
    end
  end
end

describe "packager secret exec" do
  it "runs a command with only the named secrets and masks them" do
    with_secret_project("") do |project|
      project.store("DEMO_TOKEN", TOKEN)
      project.store("DEMO_KEY", KEY)
      script = %q(echo "token $DEMO_TOKEN"; echo "other[$DEMO_KEY]" >&2; test "$DEMO_TOKEN" = fake-token-value)
      status, output, errors = project.cli("secret", "exec", "DEMO_TOKEN", "--project", project.root, "--", "sh", "-c", script)
      status.should eq(0), errors
      output.should eq("token ***\n")
      errors.should eq("other[]\n")
    end
  end

  it "prefers the environment and passes options of the command on" do
    with_secret_project("") do |project|
      project.store("DEMO_TOKEN", TOKEN)
      status, output, _ = project.cli("secret", "exec", "--project", project.root, "DEMO_TOKEN", "--",
        "sh", "-c", %q(test "$DEMO_TOKEN" = from-outside && echo "$@"), "sh", "--project", "--", "--help",
        environment: {"DEMO_TOKEN" => "from-outside"})
      status.should eq(0)
      output.should eq("--project -- --help\n")
    end
  end

  it "runs nothing without all secrets, a command or valid names" do
    with_secret_project("") do |project|
      project.store("DEMO_TOKEN", TOKEN)
      marker = File.join(project.root, "marker")
      {
        ["DEMO_TOKEN", "DEMO_KEY", "--", "touch", marker]     => "secrets not set: DEMO_KEY",
        ["--", "touch", marker]                               => "at least one secret",
        ["DEMO_TOKEN", "touch", marker]                       => "a command after --",
        ["DEMO_TOKEN", "--"]                                  => "a command after --",
        ["DEMO_KEY=#{TOKEN}", "--", "touch", marker]          => "accepts only names",
        ["DEMO_TOKEN", "--", "missing-program-of-this-spec"]  => "could not run the command",
        ["DEMO_TOKEN", "--", "sh", "-c", "exit 3 # #{TOKEN}"] => "the command failed with status 3",
      }.each do |arguments, message|
        status, output, errors = project.cli(*{"secret", "exec", "--project", project.root}, rest: arguments)
        status.should eq(1)
        errors.should contain(message)
        (output + errors).should_not contain(TOKEN)
      end
      File.exists?(marker).should be_false
    end
  end
end

describe "secrets of packaging actions" do
  it "stops before the first action when one is missing" do
    with_secret_project(PACKAGE) do |project|
      status, _, errors = project.cli("build", project.root)
      status.should eq(1)
      errors.should contain("secrets not set: DEMO_KEY")
      File.exists?(File.join(project.root, "started")).should be_false
    end
  end

  {"build", "ci"}.each do |command|
    it "passes and masks them in #{command}" do
      with_secret_project(PACKAGE) do |project|
        project.store("DEMO_KEY", KEY)
        status, output, errors = project.cli(command, project.root)
        errors.should eq("")
        status.should eq(0)
        output.should contain("post ***")
        output.should_not contain("fake-key-line")
      end
    end
  end
end

describe "packager package" do
  it "starts the configured command with the options, the manifest's default and the secrets" do
    with_secret_project(PACKAGE) do |project|
      commit_all(project.root)
      project.configure(RELEASE)
      project.store("DEMO_KEY", KEY)
      {
        [] of String         => "args:--release\n",
        ["--level", "minor"] => "args:minor --release\n",
        ["--no-release"]     => "args:\n",
        ["--local"]          => "args:--local\n",
      }.each do |options, expected|
        output = IO::Memory.new
        with_environment({"XDG_CONFIG_HOME" => project.home}) do
          Packager::CLI.new(["package", project.root] + options, output, output).run.should eq(0)
        end
        output.to_s.should contain(expected)
        output.to_s.should contain("key ***")
        output.to_s.should_not contain("fake-key-line")
      end
    end
  end

  it "shows the command and missing secrets without running it" do
    with_secret_project(PACKAGE) do |project|
      commit_all(project.root)
      project.configure(RELEASE)
      status, output, _ = project.cli("package", project.root, "--dry-run")
      status.should eq(0)
      output.should contain("secret DEMO_KEY: missing")
      output.should_not contain("args:--release\n")
    end
  end

  it "refuses to start without a command, a repository or valid options" do
    with_secret_project(PACKAGE) do |project|
      project.cli("package", project.root)[2].should contain("set package.command in")
      project.configure(RELEASE)
      project.cli("package", project.root)[0].should eq(1)
      commit_all(project.root)
      project.store("DEMO_KEY", KEY)
      project.cli("package", project.root, "--level", "huge")[2].should contain("unknown level")
      project.cli("package", project.root, "--local", "--release")[2].should contain("--local only builds")
    end
  end

  it "refuses to release from a workflow" do
    with_secret_project(PACKAGE) do |project|
      commit_all(project.root)
      project.configure(RELEASE)
      project.store("DEMO_KEY", KEY)
      status, output, errors = project.cli("package", project.root, environment: {"PACKAGER_WORKFLOW" => "test"})
      status.should eq(1)
      errors.should contain("must not start a release")
      output.should_not contain("args:")
    end
  end

  it "fails when the command fails" do
    with_secret_project("") do |project|
      commit_all(project.root)
      project.configure("package: { command: [sh, -c, 'exit 3'] }\n")
      status, _, errors = project.cli("package", project.root)
      status.should eq(1)
      errors.should contain("status 3")
    end
  end
end
