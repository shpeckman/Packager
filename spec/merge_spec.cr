require "./spec_helper"

private MACHINES = ["x86_64", "aarch64"]

private def with_split_build(repository : String? = "example/demo", &)
  with_project do |root|
    Dir.mkdir_p(File.join(root, "bin"))
    File.write(File.join(root, "bin/demo"), "#!/bin/sh\necho demo\n")
    File.chmod(File.join(root, "bin/demo"), 0o755)
    manifest = {name: "demo", version: "1.2.0", formats: ["run"], files: ["bin/demo"], platforms: MACHINES}
    manifest = manifest.merge({repository: repository}) if repository
    File.write(File.join(root, "packager.json"), manifest.to_json)
    MACHINES.each do |machine|
      result = run_cli(["build", root, "--platform", machine])
      fail(result[2]) unless result[0] == 0
    end
    yield root, MACHINES.map { |machine| File.join(root, "dist/demo-1.2.0-#{machine}.run") }
  end
end

describe Packager::ArtifactMerge do
  it "writes the same install script as one build of all platforms" do
    with_split_build do |root, artifacts|
      script = File.join(root, "dist/install.sh")
      File.exists?(script).should be_false
      result = run_cli(["merge", "--project", root] + artifacts)
      result[2].should eq("")
      result[0].should eq(0)
      merged = File.read(script)
      run_cli(["build", root])[0].should eq(0)
      File.read(script).should eq(merged)
    end
  end

  it "writes checksums that sha256sum accepts and leaves no workspace" do
    with_split_build(nil) do |root, artifacts|
      run_cli(["merge", "--project", root] + artifacts)[0].should eq(0)
      dist = File.join(root, "dist")
      Process.run("sha256sum", ["-c", "--quiet", "SHA256SUMS"], chdir: dist).success?.should be_true
      File.exists?(File.join(dist, "install.sh")).should be_false
      Dir.children(dist).none?(&.starts_with?(".packager-")).should be_true
    end
  end

  it "refuses missing, foreign and damaged artifacts without writing" do
    with_split_build do |root, artifacts|
      dist = File.join(root, "dist")
      foreign = File.join(dist, "other-1.2.0-x86_64.run")
      File.copy(artifacts[0], foreign)
      {
        [artifacts[0]]        => "install.sh requires demo-1.2.0-aarch64.run",
        artifacts + [foreign] => "other-1.2.0-x86_64.run is not a package of demo 1.2.0",
        [] of String          => "merge requires at least one artifact",
      }.each do |paths, message|
        result = run_cli(["merge", "--project", root] + paths)
        result[0].should_not eq(0)
        result[2].should contain(message)
      end
      File.open(artifacts[1], "a", &.print("x"))
      run_cli(["merge", "--project", root] + artifacts)[0].should_not eq(0)
      File.exists?(File.join(dist, "SHA256SUMS")).should be_false
    end
  end
end
