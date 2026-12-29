require "./spec_helper"

private def write(root : String, path : String, content : String) : Nil
  file = File.join(root, path)
  Dir.mkdir_p(File.dirname(file))
  File.write(file, content)
end

private def write_member(root : String, path : String, name : String, needs = [] of String) : Nil
  write(root, "#{path}/packager.yml", {name: name, version: "1.0.0", files: ["src/**"], needs: needs}.to_yaml)
  write(root, "#{path}/src/main", "1\n")
end

private def write_root(root : String, members : Array(String)) : Nil
  write(root, "packager.yml", {name: "root", version: "1.0.0", files: ["README.md"], workspace: {members: members}}.to_yaml)
end

# The app needs lib, which needs core. The tool needs nothing.
private def with_workspace(& : String ->)
  with_project do |root|
    write_root(root, ["packages/*", "tools/cli"])
    write_member(root, "packages/app", "app", ["lib"])
    write_member(root, "packages/core", "core")
    write_member(root, "packages/lib", "lib", ["core"])
    write_member(root, "tools/cli", "cli")
    write(root, "packages/notes/README.md", "no manifest\n")
    commit_all(root)
    yield root
  end
end

private def listed(root : String, *options) : Array(String)
  status, stdout, stderr = run_cli(["workspace", root, "--json"] + options.to_a)
  status.should eq(0), stderr
  JSON.parse(stdout).as_a.map(&.["name"].as_s)
end

private def refused(root : String, *options) : String
  status, _, stderr = run_cli(["workspace", root] + options.to_a)
  status.should eq(1)
  stderr
end

describe "packager workspace" do
  it "lists the members after those they need" do
    with_workspace do |root|
      status, stdout, stderr = run_cli(["workspace", File.join(root, "packages/app")])
      status.should eq(0), stderr
      stdout.should eq("core  packages/core\nlib   packages/lib\napp   packages/app\ncli   tools/cli\n")
      member = JSON.parse(run_cli(["workspace", root, "--json"])[1])[1]
      member.should eq(JSON.parse(%({"name": "lib", "version": "1.0.0", "path": "packages/lib", "needs": ["core"]})))
    end
  end

  it "lists changed members and those that need them" do
    with_workspace do |root|
      listed(root, "--since", "HEAD").should be_empty
      run_cli(["workspace", root, "--since", "HEAD"])[1].should eq("no member changed since HEAD\n")

      write(root, "tools/cli/src/main", "2\n")
      listed(root, "--since", "HEAD").should eq(["cli"])
      write(root, "packages/lib/src/new", "untracked\n")
      listed(root, "--since", "HEAD").should eq(["lib", "app", "cli"])
      commit_all(root)
      listed(root, "--since", "HEAD~1").should eq(["lib", "app", "cli"])

      write(root, "README.md", "outside\n")
      listed(root, "--since", "HEAD").should eq(["core", "lib", "app", "cli"])
      refused(root, "--since", "nope").should contain("nope is not a commit")
    end
  end

  it "counts both places of a moved file" do
    with_workspace do |root|
      git(root, "mv", "tools/cli/src/main", "packages/app/src/moved")
      listed(root, "--since", "HEAD").should eq(["app", "cli"])
    end
  end

  it "ignores what only the other branch changed" do
    with_workspace do |root|
      git(root, "branch", "base")
      write(root, "tools/cli/src/main", "2\n")
      commit_all(root)
      git(root, "branch", "topic")
      git(root, "checkout", "--quiet", "base")
      write(root, "packages/core/src/main", "2\n")
      commit_all(root)
      git(root, "checkout", "--quiet", "topic")
      listed(root, "--since", "base").should eq(["cli"])
    end
  end

  it "rejects invalid workspaces" do
    with_workspace do |root|
      write_root(root, ["packages/*", "nothing/*"])
      refused(root).should contain(%(matches the workspace member "nothing/*"))
      run_cli(["check", root])[2].should contain(%(matches the workspace member "nothing/*"))
      write_root(root, ["../other"])
      refused(root).should contain("must not contain '.' or '..'")
      write_root(root, [] of String)
      refused(root).should contain("/workspace/members: Expected at least 1 items")

      write_root(root, ["packages/*"])
      write_member(root, "packages/core", "core", ["app"])
      refused(root).should contain("workspace needs form a cycle: app -> lib -> core -> app")
      write_member(root, "packages/core", "core", ["none"])
      refused(root).should contain(%("core" needs unknown member "none"))
      write_member(root, "packages/core", "lib")
      refused(root).should contain(%(packages/core and packages/lib are both called "lib"))

      write(root, "packager.yml", "name: root\nversion: 1.0.0\nfiles: [README.md]\n")
      refused(root).should contain("has no workspace")
    end
  end

  it "checks the members with the manifest" do
    with_workspace do |root|
      status, stdout, stderr = run_cli(["check", root])
      status.should eq(0), stderr
      stdout.should contain("workspace: core, lib, app, cli\n")
      run_cli(["check", File.join(root, "packages/app")])[0].should eq(0)
      FileUtils.rm_rf(File.join(root, ".git"))
      run_cli(["check", root])[1].should contain("workspace: core, lib, app, cli\n")
    end
  end
end

describe Packager::Workspace do
  it "finds the innermost member of a path" do
    with_workspace do |root|
      write_root(root, ["packages/*", "packages/core/plugins/*"])
      write_member(root, "packages/core/plugins/x", "x")
      workspace = RepoUtil.open(root).workspace
      workspace.member_at("packages/core/src/main").try(&.name).should eq("core")
      workspace.member_at("packages/core/plugins/x/src/main").try(&.name).should eq("x")
      workspace.member_at("packages/corelib/file").should be_nil
    end
  end
end
