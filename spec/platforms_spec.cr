require "./spec_helper"

# Creates a project for *platforms* whose pre-packaging action runs *pre*.
private def create_platform_project(root : String, pre : String? = nil, post : String? = nil, platforms = ["x86_64", "aarch64"], formats = ["tar.gz"], files : Array(String)? = nil) : Nil
  create_action_project(root, pre: pre, post: post, files: files)
  path = File.join(root, "packager.json")
  manifest = Packager::Manifest.from_json(File.read(path))
  manifest.platforms = platforms
  manifest.formats = formats
  File.write(path, manifest.to_pretty_json + '\n')
end

private def packages(root : String) : Array(String)
  Dir.children(File.join(root, "dist")).reject(&.ends_with?(".sha256")).sort!
end

private def read_entry(archive : String, entry : String) : String
  Packager::Command.run!("tar", ["-xzOf", archive, "./#{entry}"])
end

# Writes an executable that has only the ELF header of an x86_64 program.
private def write_elf(path : String) : Nil
  header = Bytes.new(64)
  Bytes[0x7f, 0x45, 0x4c, 0x46, 2, 1, 1].copy_to(header)
  header[18] = 62
  File.write(path, header)
  File.chmod(path, 0o755)
end

private def run_installer(root : String, installer : String, machine : String, *arguments : String) : {Bool, String}
  tools = File.join(root, "tools")
  Dir.mkdir_p(tools)
  File.write(File.join(tools, "uname"), "#!/bin/sh\necho #{machine}\n")
  File.chmod(File.join(tools, "uname"), 0o755)
  output = IO::Memory.new
  status = Process.run("sh", [installer] + arguments.to_a, env: {"PATH" => "#{tools}:#{ENV["PATH"]}"}, output: output, error: output)
  {status.success?, output.to_s}
end

describe "platforms" do
  it "builds separate packages for every platform" do
    with_project do |root|
      create_platform_project(
        root,
        pre: %(printf '%s of %s' "$PACKAGER_PLATFORM" "$PACKAGER_PLATFORMS" > assets/platform.txt),
        post: %(printf '%s|%s|%s' "$PACKAGER_PLATFORM" "$PACKAGER_PLATFORMS" "$PACKAGER_ARTIFACTS" > post.txt),
        formats: ["tar.gz", "zip"]
      )
      status, output, errors = run_cli(["build", root, "--json"])
      errors.should contain("for aarch64")
      status.should eq(0)
      packages(root).should eq([
        "demo-1.2.0-aarch64.tar.gz", "demo-1.2.0-aarch64.zip",
        "demo-1.2.0-x86_64.tar.gz", "demo-1.2.0-x86_64.zip",
      ])
      {"x86_64", "aarch64"}.each do |platform|
        archive = File.join(root, "dist/demo-1.2.0-#{platform}.tar.gz")
        read_entry(archive, "assets/platform.txt").should eq("#{platform} of x86_64,aarch64")
        File.exists?("#{archive}.sha256").should be_true
      end
      artifacts = JSON.parse(output)["artifacts"].as_a
      artifacts.map { |artifact| {artifact["platform"], artifact["format"]} }.should eq([
        {"x86_64", "tar.gz"}, {"x86_64", "zip"}, {"aarch64", "tar.gz"}, {"aarch64", "zip"},
      ])
      File.read(File.join(root, "post.txt")).should eq("|x86_64,aarch64|#{artifacts.map(&.["path"]).join('\n')}")
    end
  end

  it "does not package the output of the previous platform" do
    with_project do |root|
      create_platform_project(root, files: ["**"])
      run_cli(["build", root])[0].should eq(0)
      entries = Packager::Artifact.inspect(File.join(root, "dist/demo-1.2.0-aarch64.tar.gz")).entries
      entries.any?(&.includes?("dist")).should be_false
      entries.any?(&.includes?("bin/demo")).should be_true
    end
  end

  it "keeps names, reports and actions unchanged without platforms" do
    with_project do |root|
      create_platform_project(root, pre: %(printf '[%s]' "$PACKAGER_PLATFORM" > assets/platform.txt), platforms: [] of String)
      File.read(File.join(root, "packager.json")).should_not contain("platforms")
      status = 0
      output = ""
      with_environment({"PACKAGER_PLATFORM" => "aarch64"}) { status, output, _ = run_cli(["build", root, "--json"]) }
      status.should eq(0)
      packages(root).should eq(["demo-1.2.0.tar.gz"])
      JSON.parse(output)["artifacts"][0].as_h.has_key?("platform").should be_false
      # A build started by the action of another build must not inherit its platform.
      read_entry(File.join(root, "dist/demo-1.2.0.tar.gz"), "assets/platform.txt").should eq("[]")
      run_cli(["check", root])[1].should_not contain("platforms:")
    end
  end

  it "publishes nothing when a later platform fails" do
    with_project do |root|
      create_platform_project(root, pre: %(echo "$PACKAGER_PLATFORM" > assets/platform.txt; test ! -e fail || test "$PACKAGER_PLATFORM" = x86_64))
      run_cli(["build", root])[0].should eq(0)
      before = Dir.children(File.join(root, "dist")).sort!.map { |file| {file, Packager::Checksum.file(File.join(root, "dist", file))} }
      File.write(File.join(root, "assets/new.txt"), "new")
      File.write(File.join(root, "fail"), "")
      status, _, errors = run_cli(["build", root])
      status.should eq(1)
      errors.should contain("pre-packaging action 1 for aarch64 failed")
      Dir.children(File.join(root, "dist")).sort!.map { |file| {file, Packager::Checksum.file(File.join(root, "dist", file))} }.should eq(before)
    end
  end

  it "explains that an action removed the output directory" do
    [["x86_64", "aarch64"], [] of String].each do |platforms|
      with_project do |root|
        create_platform_project(root, pre: "rm -rf dist", platforms: platforms)
        status, _, errors = run_cli(["build", root])
        status.should eq(1)
        errors.should contain("a pre-packaging action removed the output directory")
      end
    end
  end

  it "rejects a program that was built for another platform" do
    with_project do |root|
      create_platform_project(root)
      write_elf(File.join(root, "bin/demo"))
      status, _, errors = run_cli(["build", root])
      status.should eq(1)
      errors.should contain("the entrypoint bin/demo was built for x86_64, not for aarch64")
      Dir.children(File.join(root, "dist")).should be_empty
      run_cli(["build", root, "--platform", "x86_64"])[0].should eq(0)
      packages(root).should eq(["demo-1.2.0-x86_64.tar.gz"])
    end
  end

  it "reads the machine of ELF files only" do
    with_project do |root|
      path = File.join(root, "file")
      write_elf(path)
      Packager::Elf.platform(path).should eq("x86_64")
      header = File.open(path, &.getb_to_end)
      header[4] = 1
      header[18] = 3
      File.write(path, header)
      Packager::Elf.platform(path).should eq("32-bit ELF machine 3")
      {"", "\x7fELF", "#!/bin/sh\necho a longer script\n"}.each do |content|
        File.write(path, content)
        Packager::Elf.platform(path).should be_nil
      end
    end
  end

  it "builds selected platforms in the order of the manifest" do
    with_project do |root|
      create_platform_project(root, pre: %(echo "$PACKAGER_PLATFORM $PACKAGER_PLATFORMS" >> log), platforms: ["x86_64", "aarch64", "riscv64"])
      run_cli(["build", root, "--platform", "riscv64,x86_64"])[0].should eq(0)
      File.read_lines(File.join(root, "log")).should eq(["x86_64 x86_64,riscv64", "riscv64 x86_64,riscv64"])
      {
        "s390x"         => %(the manifest does not declare the platform "s390x"; choose x86_64, aarch64, riscv64),
        "x86_64,x86_64" => "platforms must not contain duplicates",
      }.each do |selection, message|
        status, _, errors = run_cli(["build", root, "--platform", selection])
        status.should eq(1)
        errors.should contain(message)
      end
      run_cli(["check", root])[1].should contain("platforms: x86_64, aarch64, riscv64")
    end
    with_project do |root|
      create_platform_project(root, platforms: [] of String)
      status, _, errors = run_cli(["build", root, "--platform", "x86_64"])
      status.should eq(1)
      errors.should contain("the manifest declares no platforms")
    end
  end

  it "rejects unknown and repeated platforms in the manifest" do
    {["sparc"], ["x86_64", "x86_64"]}.each do |platforms|
      with_project do |root|
        create_platform_project(root, platforms: platforms)
        status, _, errors = run_cli(["check", root])
        status.should eq(1)
        errors.should contain("/platforms")
      end
    end
  end

  it "checks the reproducibility of every platform" do
    with_project do |root|
      create_platform_project(root, pre: %(echo "$PACKAGER_PLATFORM" > assets/platform.txt))
      run_cli(["ci", root, "--reproducible"])[0].should eq(0)
    end
    with_project do |root|
      create_platform_project(root, pre: %(rm -f assets/log; test "$PACKAGER_PLATFORM" = x86_64 || { echo run >> runs; cp runs assets/log; }))
      status, _, errors = run_cli(["ci", root, "--reproducible"])
      status.should eq(1)
      errors.should contain("aarch64 tar.gz: first")
      errors.should_not contain("x86_64 tar.gz: first")
    end
  end

  it "installs only on machines of the platform" do
    with_project do |root|
      create_platform_project(root, formats: ["run"])
      run_cli(["build", root])[0].should eq(0)
      {
        {"x86_64", "x86_64", true}, {"x86_64", "amd64", true}, {"x86_64", "aarch64", false},
        {"aarch64", "aarch64", true}, {"aarch64", "arm64", true}, {"aarch64", "x86_64", false},
      }.each_with_index do |(platform, machine, expected), index|
        installer = File.join(root, "dist/demo-1.2.0-#{platform}.run")
        prefix = File.join(root, "prefix#{index}")
        success, output = run_installer(root, installer, machine, "--prefix", prefix, "--force")
        success.should eq(expected)
        File.exists?(File.join(prefix, "bin/demo")).should eq(expected)
        output.should contain("this package is for #{platform}, but this machine is #{machine}") unless expected
        run_installer(root, installer, machine, "--verify")[0].should be_true
        run_installer(root, installer, machine, "--list")[1].should contain("bin/demo")
      end
    end
  end
end
