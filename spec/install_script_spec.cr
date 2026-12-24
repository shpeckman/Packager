require "./spec_helper"

private INSTALL_SCRIPT = File.expand_path("../install.sh", __DIR__)

private def write_tool(root : String, name : String, script : String) : Nil
  path = File.join(root, "tools", name)
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "#!/bin/sh\n#{script}")
  File.chmod(path, 0o755)
end

# Publishes a package of *tag* whose binary prints its version, and a curl that serves it.
private def publish(root : String, tag : String = "v1.2.3", latest : String = "https://github.com/o/r/releases/tag/v1.2.3", machine : String? = "x86_64") : String
  assets = File.join(root, "assets")
  Dir.mkdir_p(File.join(root, "package/bin"))
  Dir.mkdir_p(assets)
  binary = File.join(root, "package/bin/packager")
  File.write(binary, "#!/bin/sh\necho #{tag}\n")
  File.chmod(binary, 0o755)
  archive = {"Packager", tag.lchop('v'), machine}.to_a.compact.join('-') + ".tar.gz"
  Packager::Command.run!("tar", ["-czf", File.join(assets, archive), "-C", File.join(root, "package"), "bin"])
  File.write(File.join(assets, "#{archive}.sha256"), "#{Packager::Checksum.file(File.join(assets, archive))}  #{archive}\n")

  write_tool(root, "uname", %([ "$1" = -m ] && echo "${FAKE_MACHINE:-x86_64}" || echo Linux\n))
  write_tool(root, "curl", <<-SH)
    output=
    head=
    location=
    format=
    while [ $# -gt 0 ]; do
      case $1 in
        --output) output=$2; shift ;;
        --head) head=yes ;;
        --location) location=yes ;;
        --write-out) format=$2; shift ;;
        --proto) shift ;;
        -*) ;;
        *) url=$1 ;;
      esac
      shift
    done
    printf '%s\\n' "$url" >> '#{root}/requests'
    if [ -n "$head" ]; then
      # Like curl, name the final URL only when asked to follow and print it.
      [ "$location $format" = 'yes %{url_effective}' ] && printf '%s' '#{latest}'
      exit 0
    fi
    [ -f '#{assets}'/"${url##*/}" ] || { echo 'curl: (22) error: 404' >&2; exit "${FAKE_CURL_STATUS:-22}"; }
    cp '#{assets}'/"${url##*/}" "$output"

    SH
  File.join(assets, archive)
end

private def install(root : String, environment = {} of String => String) : {Bool, String}
  Dir.mkdir_p(File.join(root, "tmp"))
  output = IO::Memory.new
  defaults = {
    "PATH"                  => "#{root}/tools:#{ENV["PATH"]}",
    "HOME"                  => File.join(root, "home"),
    "TMPDIR"                => File.join(root, "tmp"),
    "PACKAGER_REPOSITORY"   => nil,
    "PACKAGER_PREFIX"       => nil,
    "PACKAGER_BINDIR"       => nil,
    "PACKAGER_TAG"          => nil,
    "PACKAGER_DOWNLOAD_URL" => nil,
  } of String => String?
  status = Process.run("sh", [INSTALL_SCRIPT], env: defaults.merge(environment), output: output, error: output)
  # Whatever happens, no temporary files stay behind.
  Dir.children(File.join(root, "tmp")).should be_empty
  {status.success?, output.to_s}
end

private def requests(root : String) : Array(String)
  File.read_lines(File.join(root, "requests"))
end

describe "install.sh" do
  it "installs the latest release" do
    with_project do |root|
      publish(root)
      success, output = install(root)
      output.should contain("Installed packager v1.2.3")
      success.should be_true
      requests(root).should eq([
        "https://github.com/shpeckman/Packager/releases/latest",
        "https://github.com/shpeckman/Packager/releases/download/v1.2.3/Packager-1.2.3-x86_64.tar.gz",
        "https://github.com/shpeckman/Packager/releases/download/v1.2.3/Packager-1.2.3-x86_64.tar.gz.sha256",
      ])
      Packager::Command.run!(File.join(root, "home/.local/bin/packager"), ["--version"]).should contain("v1.2.3")
      Dir.children(File.join(root, "home/.local/bin")).should eq(["packager"])
    end
  end

  it "installs a chosen release of a fork into a chosen directory" do
    with_project do |root|
      publish(root, "v0.9.0")
      success, _ = install(root, {
        "PACKAGER_TAG" => "v0.9.0", "PACKAGER_REPOSITORY" => "me/fork", "PACKAGER_BINDIR" => File.join(root, "my bin"),
      })
      success.should be_true
      requests(root).first.should eq("https://github.com/me/fork/releases/download/v0.9.0/Packager-0.9.0-x86_64.tar.gz")
      File.exists?(File.join(root, "my bin/packager")).should be_true
    end
  end

  it "installs the package of another machine" do
    with_project do |root|
      publish(root, machine: "aarch64")
      success, _ = install(root, {"FAKE_MACHINE" => "arm64"})
      success.should be_true
      requests(root)[1].should end_with("/Packager-1.2.3-aarch64.tar.gz")
    end
  end

  it "installs older releases without the machine in the name on x86_64 only" do
    with_project do |root|
      publish(root, machine: nil)
      success, output = install(root, {"FAKE_MACHINE" => "aarch64"})
      success.should be_false
      output.should contain("curl: (22)")
      output.should contain("Packager-1.2.3-aarch64.tar.gz; build from source with: make install")
      success, output = install(root)
      success.should be_true
      output.should_not contain("curl: (22)")
      requests(root).last.should end_with("/Packager-1.2.3.tar.gz.sha256")
    end
  end

  it "does not take a failed connection for an older release" do
    with_project do |root|
      publish(root, machine: nil)
      success, output = install(root, {"FAKE_CURL_STATUS" => "7"})
      success.should be_false
      output.should contain("could not download")
      requests(root).last.should end_with("/Packager-1.2.3-x86_64.tar.gz")
    end
  end

  it "keeps the installed binary when the checksum differs" do
    with_project do |root|
      archive = publish(root)
      File.write("#{archive}.sha256", "#{"0" * 64}  #{File.basename(archive)}\n")
      installed = File.join(root, "home/.local/bin/packager")
      Dir.mkdir_p(File.dirname(installed))
      File.write(installed, "old\n")
      success, output = install(root)
      success.should be_false
      output.should contain("archive checksum verification failed")
      File.read(installed).should eq("old\n")
    end
  end

  it "does not install into a directory in the place of the program" do
    with_project do |root|
      publish(root)
      directory = File.join(root, "home/.local/bin/packager")
      Dir.mkdir_p(directory)
      success, output = install(root)
      success.should be_false
      output.should contain("a directory is in the place of the program: #{directory}")
      Dir.children(directory).should be_empty
    end
  end

  it "explains why nothing can be installed" do
    with_project do |root|
      publish(root, latest: "https://github.com/o/r/releases")
      {
        { {} of String => String, "could not find the latest release of shpeckman/Packager" },
        { {"FAKE_MACHINE" => "riscv64"}, "no published package for riscv64; build from source" },
        { {"PACKAGER_TAG" => "v9.9.9"}, "could not download https://github.com/shpeckman/Packager/releases/download/v9.9.9/Packager-9.9.9.tar.gz" },
        { {"PACKAGER_DOWNLOAD_URL" => "https://example.invalid"}, "PACKAGER_DOWNLOAD_URL needs PACKAGER_TAG" },
      }.each do |environment, message|
        success, output = install(root, environment)
        success.should be_false
        output.should contain(message)
      end
      # Either request may have failed for the reason that matters.
      install(root, {"PACKAGER_TAG" => "v9.9.9"})[1].scan("error: 404").size.should eq(2)
      Dir.exists?(File.join(root, "home")).should be_false
    end
  end
end
