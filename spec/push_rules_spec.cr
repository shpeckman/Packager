require "./spec_helper"

private RECORD = %q(run: [sh, -c, 'echo "$PACKAGER_WORKFLOW $PACKAGER_REF" >> "$RECORD"'])

private RULES = <<-YAML

  pushes:
    - refs: [refs/heads/*]
      workflows: [test]
    - refs: ["refs/tags/v*"]
      workflows: [publish]
      phase: after

  YAML

private def rules_project(root : String) : {String, String, String}
  project = File.join(root, "project")
  remote = File.join(root, "remote.git")
  Dir.mkdir(project)
  create_workflow_project(project, <<-YAML)
    test:
      steps:
        - #{RECORD}
    publish:
      steps:
        - #{RECORD}
    YAML
  File.write(File.join(project, "packager.yml"), RULES, mode: "a")
  commit = commit_all(project)
  git(root, "init", "--bare", "--quiet", remote)
  git(project, "remote", "add", "origin", remote)
  {project, remote, commit}
end

private def fake_packager(root : String) : String
  path = File.join(root, "fake-packager")
  File.write(path, "#!/bin/sh\necho \"$@\" >> '#{root}/packager.log'\ncat >> '#{root}/packager.log'\n")
  File.chmod(path, 0o755)
  path
end

private def environment(root : String) : Hash(String, String)
  fake_command(root, "gh", "exit 0").merge({"RECORD" => File.join(root, "record")})
end

private def pre_push(root, project, remote, lines, *options) : {Int32, String}
  errors = IO::Memory.new
  status = 0
  with_environment(environment(root)) do
    status = Packager::CLI.new(["hook", "pre-push"] + options.to_a + [project, "origin", remote],
      IO::Memory.new, errors, IO::Memory.new(lines), fake_packager(root)).run
  end
  {status, errors.to_s}
end

private def recorded(root) : String
  path = File.join(root, "record")
  File.exists?(path) ? File.read(path) : ""
end

describe "workflow inputs" do
  it "inserts given and default values" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        vendor:
          inputs:
            tag: {}
            mode: {default: fast}
          steps:
            - run: [echo, "got {input.tag} {input.mode}"]
        YAML
      status, stdout, stderr = run_cli(["run", "vendor", root, "--input", "tag=a=b"])
      status.should eq(0), stderr
      (stdout + stderr).should contain("got a=b fast")
    end
  end

  it "rejects missing and undeclared inputs" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        vendor:
          inputs:
            tag: {}
          steps:
            - run: [echo, "{input.tag}"]
        YAML
      status, _, stderr = run_cli(["run", "vendor", root])
      status.should eq(1)
      stderr.should contain(%(needs the input "tag"; pass --input tag=VALUE))
      status, _, stderr = run_cli(["run", "vendor", root, "--input", "tag=1", "--input", "other=1"])
      status.should eq(1)
      stderr.should contain(%(has no input "other"))
    end
  end

  it "rejects a placeholder for an undeclared input" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        vendor:
          steps:
            - run: [echo, "{input.tag}"]
        YAML
      status, _, stderr = run_cli(["check", root])
      status.should eq(1)
      stderr.should contain(%(uses unknown input "tag"))
    end
  end
end

describe Packager::PushRule do
  {
    {"refs/heads/*", "refs/heads/main", true},
    {"refs/heads/*", "refs/heads/feat/a", false},
    {"refs/heads/**", "refs/heads/feat/a", true},
    {"refs/tags/v*", "refs/tags/v1.0.0", true},
    {"refs/tags/v*", "refs/tags/grammars-1", false},
  }.each do |(pattern, ref, expected)|
    it "#{expected ? "matches" : "does not match"} #{ref} with #{pattern}" do
      rule = Packager::PushRule.from_json({refs: [pattern], workflows: ["test"]}.to_json)
      rule.match?(ref).should eq(expected)
    end
  end

  it "matches changed paths" do
    rule = Packager::PushRule.from_json({refs: ["refs/heads/*"], workflows: ["test"], paths: ["core/**", "shard.yml"]}.to_json)
    rule.match?("refs/heads/main", ["README.md", "core/src/a.cr"]).should be_true
    rule.match?("refs/heads/main", ["README.md", "corelib/a.cr"]).should be_false
    rule.match?("refs/heads/main").should be_true
    rule.match?("refs/tags/v1", ["shard.yml"]).should be_false
  end

  {
    {"refs: [main]\n    workflows: [test]", %(/pushes/0/refs/0: Expected to match "^refs/")},
    {"refs: []\n    workflows: [test]", "/pushes/0/refs: Expected at least 1 items"},
    {"refs: [refs/heads/main]\n    workflows: []", "/pushes/0/workflows: Expected at least 1 items"},
    {"refs: [refs/heads/main]\n    workflows: [nope]", "names the unknown workflow"},
    {"refs: [refs/heads/main]\n    workflows: [test]\n    paths: []", "/pushes/0/paths: Expected at least 1 items"},
    {"refs: [refs/heads/main]\n    workflows: [test]\n    paths: [/src]", "path pattern must be relative"},
    {"refs: [refs/heads/main]\n    workflows: [test]\n    paths: ['src/[']", "invalid path pattern"},
  }.each do |(rule, message)|
    it "rejects a rule: #{message}" do
      with_project do |root|
        create_workflow_project(root, "test:\n  steps:\n    - run: [\"true\"]")
        File.write(File.join(root, "packager.yml"), "\npushes:\n  - #{rule}\n", mode: "a")
        status, _, stderr = run_cli(["check", root])
        status.should eq(1)
        stderr.should contain(message)
      end
    end
  end
end

describe "push rules hook" do
  it "installs a hook that hands git's input to Packager" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      with_environment(environment(root)) do
        errors = IO::Memory.new
        Packager::CLI.new(["hook", "install", "--rules", project], IO::Memory.new, errors,
          IO::Memory.new, fake_packager(root)).run.should eq(0), errors.to_s
        git(project, "push", "--quiet", "origin", "HEAD:refs/heads/main")
      end
      log = File.read(File.join(root, "packager.log"))
      log.should contain("hook pre-push")
      log.should contain("origin #{remote}")
      log.should contain("#{commit} refs/heads/main")
    end
  end

  it "requires push rules in the manifest" do
    with_project do |root|
      create_workflow_project(root, "test:\n  steps:\n    - run: [\"true\"]")
      commit_all(root)
      status, _, stderr = run_cli(["hook", "install", "--rules", root])
      status.should eq(1)
      stderr.should contain("requires pushes in the manifest")
    end
  end

  it "runs the workflows of a matching branch before the push" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      zero = "0" * 40
      status, errors = pre_push(root, project, remote, "HEAD #{commit} refs/heads/main #{zero}\n")
      status.should eq(0), errors
      recorded(root).should eq("test refs/heads/main\n")
      File.exists?(File.join(root, "packager.log")).should be_false
    end
  end

  it "runs nothing for other refs and deletions" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      zero = "0" * 40
      status, errors = pre_push(root, project, remote,
        "HEAD #{commit} refs/heads/feat/a #{zero}\n(delete) #{zero} refs/heads/main #{commit}\n")
      status.should eq(0), errors
      recorded(root).should be_empty
    end
  end

  it "starts after-workflows in the background" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      status, errors = pre_push(root, project, remote, "HEAD #{commit} refs/tags/v1 #{"0" * 40}\n")
      status.should eq(0), errors
      recorded(root).should be_empty
      log = File.join(root, "packager.log")
      expected = "-- #{File.realpath(project)} #{remote} refs/tags/v1 #{commit} #{commit}"
      eventually { File.exists?(log) && File.read(log).includes?(expected) }.should be_true
    end
  end

  it "runs after-workflows once the ref is on the remote" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      git(project, "push", "--quiet", "origin", "HEAD:refs/tags/v1")
      status, stdout, stderr = run_cli(["hook", "after-push", "--", project, remote, "refs/tags/v1", commit, commit], environment(root))
      status.should eq(0), stdout + stderr
      recorded(root).should eq("publish refs/tags/v1\n")
    end
  end

  it "gives after-workflows the stored secrets of the project" do
    with_project do |root|
      project, remote, _ = rules_project(root)
      manifest = File.join(project, "packager.yml")
      File.write(manifest, File.read(manifest).sub("publish:\n", "publish:\n    secrets: [DEMO_TOKEN]\n"))
      commit = commit_all(project)
      git(project, "push", "--quiet", "origin", "HEAD:refs/tags/v1")
      values = environment(root).merge({"XDG_CONFIG_HOME" => File.join(root, "config")})
      arguments = ["hook", "after-push", "--", project, remote, "refs/tags/v1", commit, commit]
      run_cli(arguments, values)[2].should contain("secrets not set: DEMO_TOKEN")

      with_environment(values) { Packager::SecretStore.new(project).set("DEMO_TOKEN", "fake-value") }
      status, stdout, stderr = run_cli(arguments, values)
      status.should eq(0), stdout + stderr
      recorded(root).should eq("publish refs/tags/v1\n")
    end
  end

  it "runs only the rules whose paths changed" do
    with_project do |root|
      project, remote, _ = rules_project(root)
      manifest = File.join(project, "packager.yml")
      File.write(manifest, File.read(manifest).gsub("workflows: [", "paths: [core/**]\n    workflows: ["))
      first = commit_all(project)
      File.write(File.join(project, "README.md"), "other\n")
      second = commit_all(project)
      Dir.mkdir(File.join(project, "core"))
      File.write(File.join(project, "core/file"), "1\n")
      third = commit_all(project)
      log = File.join(root, "packager.log")

      status, errors = pre_push(root, project, remote,
        "HEAD #{second} refs/heads/main #{first}\nHEAD #{second} refs/tags/v1 #{first}\n")
      status.should eq(0), errors
      recorded(root).should be_empty
      errors.should_not contain("run after the push")

      pre_push(root, project, remote, "HEAD #{third} refs/heads/main #{first}\n")[0].should eq(0)
      recorded(root).should eq("test refs/heads/main\n")
      # The changes of a new branch are unknown.
      pre_push(root, project, remote, "HEAD #{second} refs/heads/new #{"0" * 40}\n")[0].should eq(0)
      recorded(root).should eq("test refs/heads/main\ntest refs/heads/new\n")

      pre_push(root, project, remote, "HEAD #{third} refs/tags/v1 #{second}\n")[0].should eq(0)
      eventually { File.exists?(log) && File.read(log).includes?("refs/tags/v1 #{third} #{third} #{second}") }.should be_true

      File.delete(File.join(root, "record"))
      git(project, "push", "--quiet", "origin", "#{second}:refs/tags/v1")
      arguments = ["hook", "after-push", "--", project, remote, "refs/tags/v1", second, second]
      run_cli(arguments + [first], environment(root))[0].should eq(0)
      recorded(root).should be_empty
      run_cli(arguments, environment(root))[0].should eq(0)
      recorded(root).should eq("publish refs/tags/v1\n")
    end
  end

  it "gives up when the ref never reaches the remote" do
    with_project do |root|
      project, remote, commit = rules_project(root)
      expect_raises(Packager::Error, "refs/tags/v1 did not reach the remote") do
        Packager::PushArrival.wait(project, remote, "refs/tags/v1", commit,
          patience: 50.milliseconds, delay: 10.milliseconds)
      end
    end
  end

  it "runs nothing for a commit without a manifest" do
    with_project do |root|
      project, remote, _ = rules_project(root)
      File.delete(File.join(project, "packager.yml"))
      commit = commit_all(project)
      lines = "HEAD #{commit} refs/heads/main #{"0" * 40}\n"

      status, errors = pre_push(root, project, remote, lines)
      status.should eq(0), errors
      errors.should contain("has no manifest")
      recorded(root).should be_empty

      pre_push(root, project, remote, lines, "test")[0].should eq(1)
    end
  end
end

describe "inputs and results of pushed workflows" do
  it "gives an input to the workflows that are needed" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        fetch:
          inputs: {tag: {}}
          steps:
            - run: [echo, "fetch {input.tag}"]
        vendor:
          needs: [fetch]
          inputs: {tag: {}}
          steps:
            - run: [echo, "vendor {input.tag}"]
        YAML
      status, stdout, stderr = run_cli(["run", "vendor", root, "--input", "tag=v1"])
      status.should eq(0), stderr
      (stdout + stderr).should contain("fetch v1")
      (stdout + stderr).should contain("vendor v1")
    end
  end

  it "lists the inputs of each workflow" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        vendor:
          description: Update the runtime
          inputs:
            tag: {description: Release to copy}
            mode: {default: fast}
          steps:
            - run: [echo, "{input.tag} {input.mode}"]
        YAML
      status, stdout, stderr = run_cli(["run", "--list", root])
      status.should eq(0), stderr
      stdout.should contain("--input tag  Release to copy\n")
      stdout.should contain("--input mode=fast\n")
    end
  end

  it "passes inputs only to the pushed workflows that declare them" do
    with_project do |root|
      project = File.join(root, "project")
      Dir.mkdir(project)
      create_workflow_project(project, <<-YAML)
        plain:
          steps:
            - run: [sh, -c, 'echo plain >> "$RECORD"']
        level:
          inputs: {level: {}}
          steps:
            - run: [sh, -c, 'echo "level $1" >> "$RECORD"', sh, "{input.level}"]
        YAML
      File.write(File.join(project, "packager.yml"),
        "pushes:\n  - refs: [refs/heads/main]\n    workflows: [plain, level]\n", mode: "a")
      commit = commit_all(project)
      line = "HEAD #{commit} refs/heads/main #{"0" * 40}\n"

      status, stdout, stderr = run_cli(["hook", "install", "--rules", project, "--input", "level=2"])
      status.should eq(0), stdout + stderr
      File.read(File.join(project, ".git/hooks/pre-push")).should contain("level=2")
      hook = Packager::PushHook.installed(project).should_not be_nil
      hook.origin.packager?.should be_true
      hook.workflow.should be_nil
      hook.project.should eq(File.realpath(project))

      status, errors = pre_push(root, project, "unused", line, "--input", "level=2")
      status.should eq(0), errors
      recorded(root).should eq("plain\nlevel 2\n")

      status, errors = pre_push(root, project, "unused", line)
      status.should eq(1)
      errors.should contain("workflow level needs the input \"level\"")

      status, _, stderr = run_cli(["hook", "install", "--rules", project, "--input", "level=2", "--input", "other=2"])
      status.should eq(1)
      stderr.should contain("no workflow in the manifest's pushes has an input")
      stderr.should contain("other")
    end
  end

  it "stops the push and starts nothing afterwards when a workflow before it fails" do
    with_project do |root|
      project = File.join(root, "project")
      Dir.mkdir(project)
      create_workflow_project(project, <<-YAML)
        broken:
          steps:
            - run: ["false"]
        publish:
          steps:
            - #{RECORD}
        YAML
      File.write(File.join(project, "packager.yml"), <<-YAML, mode: "a")
        pushes:
          - refs: [refs/heads/main]
            workflows: [publish]
            phase: after
          - refs: [refs/heads/main]
            workflows: [broken]

        YAML
      commit = commit_all(project)
      status, errors = pre_push(root, project, "unused", "HEAD #{commit} refs/heads/main #{"0" * 40}\n")
      status.should eq(1)
      errors.should_not contain("run after the push")
      File.exists?(File.join(root, "packager.log")).should be_false
      recorded(root).should be_empty
    end
  end

  it "reports the workflows run before the push as commit statuses" do
    with_project do |root|
      project, _, commit = rules_project(root)
      status, errors = pre_push(root, project, "git@github.com:acme/demo.git",
        "HEAD #{commit} refs/heads/main #{"0" * 40}\n", "--status")
      status.should eq(0), errors
      log = File.join(root, "packager.log")
      eventually { File.exists?(log) && File.read(log).includes?(commit) }
      File.read(log).should contain("hook report -- https://github.com/acme/demo test #{commit}")
    end
  end
end
