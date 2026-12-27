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
  it "replaces unchanged files and removes dropped ones without --force" do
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
        .should eq(["bin/demo", "man/demo"])
      receipt.should_not contain("d etc/")
      Dir.exists?(File.join(prefix, "etc")).should be_false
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

  it "keeps dropped files that were changed" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      old = build_version(root, "1.0.0", {"bin/demo" => "one", "etc/old" => "old"})
      new = build_version(root, "2.0.0", {"bin/demo" => "two"})
      run_package(old, prefix)[0].should eq(0)
      File.write(File.join(prefix, "etc/old"), "edited")
      status, output = run_package(new, prefix)
      status.should eq(0)
      output.should contain("were changed and stay:\n  #{prefix}/etc/old\n")
      File.read(File.join(prefix, "etc/old")).should eq("edited")
    end
  end

  it "replaces a dropped file by a directory" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      old = build_version(root, "1.0.0", {"etc" => "file"})
      new = build_version(root, "2.0.0", {"etc/demo" => "two"})
      run_package(old, prefix)[0].should eq(0)
      run_package(new, prefix).should eq({0, "Installed demo 2.0.0 to #{prefix}\n"})
      File.read(File.join(prefix, "etc/demo")).should eq("two")
    end
  end
end

describe "installer --uninstall" do
  it "removes everything it created, with the installer of any version" do
    with_project do |root|
      prefix = File.join(root, "a prefix")
      old = build_version(root, "1.0.0", {"bin/demo" => "one"})
      new = build_version(root, "2.0.0", {"bin/demo" => "two", "share/doc/a b/x" => "new"})
      run_package(new, prefix)[0].should eq(0)
      run_package(old, prefix, ["--uninstall"]).should eq({0, "Uninstalled demo from #{prefix}\n"})
      Dir.children(prefix).should be_empty
    end
  end

  it "keeps changed and foreign files and existing directories" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      Dir.mkdir_p(File.join(prefix, "lib"))
      installer = build_version(root, "1.0.0", {"bin/demo" => "one", "bin/tool" => "one", "lib/demo" => "one"})
      run_package(installer, prefix)[0].should eq(0)
      File.write(File.join(prefix, "bin/demo"), "edited")
      File.write(File.join(prefix, "bin/foreign"), "foreign")
      status, output = run_package(installer, prefix, ["--uninstall"])
      status.should eq(0)
      output.should contain("  #{prefix}/bin/demo\n")
      output.should_not contain("bin/foreign")
      Dir.children(File.join(prefix, "bin")).sort!.should eq(["demo", "foreign"])
      Dir.children(prefix).sort!.should eq(["bin", "lib"])
      Dir.children(File.join(prefix, "lib")).should be_empty
    end
  end

  it "keeps files that another package has recorded" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      installer = build_version(root, "1.0.0", {"bin/demo" => "one", "bin/common" => "same"})
      run_package(installer, prefix)[0].should eq(0)
      receipt = File.join(prefix, "share/packager/demo.receipt")
      common = File.read_lines(receipt).select(&.ends_with?(" bin/common"))
      File.write(File.join(prefix, "share/packager/other.receipt"), "packager receipt 1\n#{common.first}\n")
      run_package(installer, prefix, ["--uninstall"])[0].should eq(0)
      Dir.children(File.join(prefix, "bin")).should eq(["common"])
      Dir.children(File.join(prefix, "share/packager")).should eq(["other.receipt"])
    end
  end

  it "removes nothing outside the prefix" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      installer = build_version(root, "1.0.0", {"bin/demo" => "one"})
      run_package(installer, prefix)[0].should eq(0)
      File.rename(File.join(prefix, "bin"), File.join(root, "outside"))
      File.symlink(File.join(root, "outside"), File.join(prefix, "bin"))
      receipt = File.join(prefix, "share/packager/demo.receipt")
      recorded = File.read_lines(receipt).find!(&.starts_with?("f "))
      File.write(receipt, "#{File.read(receipt)}#{recorded.sub("bin/demo", "../outside/demo")}\n")
      status, output = run_package(installer, prefix, ["--uninstall"])
      status.should eq(0)
      output.should contain("  #{prefix}/bin/demo\n")
      File.read(File.join(root, "outside/demo")).should eq("one")
    end
  end

  it "stops without a receipt or with --force" do
    with_project do |root|
      prefix = File.join(root, "prefix")
      installer = build_version(root, "1.0.0", {"bin/demo" => "one"})
      status, output = run_package(installer, prefix, ["--uninstall"])
      status.should eq(1)
      output.should contain("no installation of demo is recorded in #{prefix}")
      run_package(installer, prefix)[0].should eq(0)
      run_package(installer, prefix, ["--uninstall", "--force"])[0].should eq(2)
      File.exists?(File.join(prefix, "bin/demo")).should be_true
    end
  end
end
