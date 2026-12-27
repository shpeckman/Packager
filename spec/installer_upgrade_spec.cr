require "./spec_helper"

# Builds demo *version* with *files* (path => content) and returns its installer.
private def build_version(root : String, version : String, files : Hash(String, String)) : String
  project = File.join(root, "demo-#{version}")
  files.each do |path, content|
    target = File.join(project, path)
    Dir.mkdir_p(File.dirname(target))
    File.write(target, content)
  end
  File.write(File.join(project, "packager.json"),
    {name: "demo", version: version, formats: ["run"], files: files.keys}.to_json)
  status, _, errors = run_cli(["build", project])
  fail(errors) unless status == 0
  File.join(project, "dist", "demo-#{version}.run")
end

private def run_package(installer : String, prefix : String, options = [] of String) : {Int32, String}
  output = IO::Memory.new
  status = Process.run("sh", [installer, "--prefix", prefix] + options, output: output, error: output)
  {status.exit_code, output.to_s}
end

describe "installer upgrades" do
  it "replaces unchanged files without --force" do
    with_project do |root|
      prefix = File.join(root, "a prefix")
      old = build_version(root, "1.0.0", {"bin/demo" => "one", "etc/old file" => "old"})
      new = build_version(root, "2.0.0", {"bin/demo" => "two", "man/demo" => "new"})
      run_package(old, prefix)[0].should eq(0)
      run_package(new, prefix).should eq({0, "Installed demo 2.0.0 to #{prefix}\n"})
      File.read(File.join(prefix, "bin/demo")).should eq("two")
      receipt = File.read_lines(File.join(prefix, "share/packager/demo.receipt"))
      receipt.first.should eq("packager receipt 1")
      receipt.select(&.starts_with?("f ")).map(&.split(' ', 3).last).sort!
        .should eq(["bin/demo", "etc/old file", "man/demo"])
      receipt.should contain("d etc/")
    end
  end

  it "stops on changed and foreign files" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      old = build_version(root, "1.0.0", {"bin/demo" => "one"})
      new = build_version(root, "2.0.0", {"bin/demo" => "two", "bin/extra" => "new"})
      run_package(old, prefix)[0].should eq(0)
      File.write(File.join(prefix, "bin/demo"), "edited")
      File.write(File.join(prefix, "bin/extra"), "foreign")
      status, output = run_package(new, prefix)
      status.should eq(1)
      output.should contain("#{prefix}/bin/demo\n")
      output.should contain("#{prefix}/bin/extra\n")
      File.read(File.join(prefix, "bin/demo")).should eq("edited")
      run_package(new, prefix, ["--force"])[0].should eq(0)
      File.read(File.join(prefix, "bin/demo")).should eq("two")
    end
  end

  it "installs without a receipt where share is a link" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      elsewhere = File.join(root, "elsewhere")
      Dir.mkdir_p(elsewhere)
      Dir.mkdir_p(prefix)
      File.symlink(elsewhere, File.join(prefix, "share"))
      installer = build_version(root, "1.0.0", {"bin/demo" => "one"})
      status, output = run_package(installer, prefix)
      status.should eq(0)
      output.should contain("upgrades will need --force")
      Dir.children(elsewhere).should be_empty
    end
  end

  it "repeats an interrupted upgrade" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      first = build_version(root, "1.0.0", {"bin/demo" => "one"})
      run_package(first, prefix)[0].should eq(0)
      second = build_version(root, "2.0.0", {"bin/demo" => "two"})
      File.write(File.join(prefix, "bin/demo"), "two")

      status, output = run_package(second, prefix)
      status.should eq(0), output
      File.read(File.join(prefix, "bin/demo")).should eq("two")
    end
  end
end
