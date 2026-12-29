require "./spec_helper"

private INSTALL_SCRIPT = File.expand_path("../install.sh", __DIR__)

private def write_tool(root : String, name : String, script : String) : Nil
  path = File.join(root, "tools", name)
  Dir.mkdir_p(File.dirname(path))
  File.write(path, "#!/bin/sh\n#{script}")
  File.chmod(path, 0o755)
end

# Publishes a package of *tag* whose binary prints its version, and a curl that serves it.
private def publish(root : String, tag : String = "v1.2.3", latest : String = "https://github.com/o/r/releases/tag/v1.2.3", machine : String? = "x86_64", help : String = "") : String
  assets = File.join(root, "assets")
  Dir.mkdir_p(File.join(root, "package/bin"))
  Dir.mkdir_p(assets)
  binary = File.join(root, "package/bin/packager")
  File.write(binary, "#!/bin/sh\n[ \"$1\" = --help ] && echo '#{help}' || echo #{tag}\n")
  File.chmod(binary, 0o755)
  archive = {"Packager", tag.lchop('v'), machine}.to_a.compact.join('-') + ".tar.gz"
  Packager::Executor.run!("tar", ["-czf", File.join(assets, archive), "-C", File.join(root, "package"), "bin"])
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

# Runs the installer through *command*, which gets *input* on its standard input.
private def install(root : String, environment = {} of String => String, command : Array(String) = ["sh", INSTALL_SCRIPT], input : String = "") : {Bool, String}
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
    "PACKAGER_PLUGINS"      => nil,
    "SUDO_USER"             => nil,
  } of String => String?
  status = Process.run(command[0], command[1..], env: defaults.merge(environment), input: IO::Memory.new(input), output: output, error: output)
  # Whatever happens, no temporary files stay behind.
  Dir.children(File.join(root, "tmp")).should be_empty
  {status.success?, output.to_s}
end

private def requests(root : String) : Array(String)
  File.read_lines(File.join(root, "requests"))
end

# The help line that tells the installer that the plugin works with a release.
private PLUGIN_HELP = "  packager runner list [--json]"

# The installer as `curl … | sh` runs it, in a terminal of its own.
private IN_TERMINAL = ["script", "-qec", "cat #{Process.quote(INSTALL_SCRIPT)} | sh", "/dev/null"]

private NO_TERMINAL = ["setsid", "--wait", "sh", INSTALL_SCRIPT]

private CLAUDE_INSTALL = "claude plugin install packager --marketplace shpeckman/Packager"
private PI_INSTALL     = "pi install git:github.com/shpeckman/Packager"

# Puts a claude and a pi in place that list the given plugins and record what they install.
private def write_hosts(root : String, claude : String = "[]", pi : String = "No packages installed.", status : Int32 = 0) : Nil
  {"claude" => claude, "pi" => pi}.each do |name, listed|
    write_tool(root, name, <<-SH)
      case "$*" in
        list | 'plugin list --json') echo '#{listed}' ;;
        *) echo "#{name} $*" >> '#{root}/installed'; exit #{status} ;;
      esac

      SH
  end
end

private def installed_plugins(root : String) : Array(String)
  path = File.join(root, "installed")
  File.exists?(path) ? File.read_lines(path) : [] of String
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
      Packager::Executor.run!(File.join(root, "home/.local/bin/packager"), ["--version"]).should contain("v1.2.3")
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
        { {"PACKAGER_PLUGINS" => "maybe"}, "PACKAGER_PLUGINS must be ask, yes or no: maybe" },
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

  it "asks for each agent host whether to install the plugin" do
    {
      {"y\nn\n", [CLAUDE_INSTALL]},
      {"n\nYes\n", [PI_INSTALL]},
      {"\n\n", [] of String},
    }.each do |input, expected|
      with_project do |root|
        publish(root, help: PLUGIN_HELP)
        write_hosts(root)
        success, output = install(root, command: IN_TERMINAL, input: input)
        success.should be_true
        output.should contain("Install the packager plugin for Claude Code? [y/N]")
        output.should contain("Install the packager plugin for pi? [y/N]")
        installed_plugins(root).should eq(expected)
      end
    end
  end

  it "does not ask about a plugin that is installed" do
    with_project do |root|
      publish(root, help: PLUGIN_HELP)
      write_hosts(root, claude: %([{"id": "packager@packager"}]), pi: "  git:github.com/shpeckman/Packager")
      success, output = install(root, command: IN_TERMINAL)
      success.should be_true
      output.should_not contain("Install the packager plugin")
      installed_plugins(root).should be_empty
    end
  end

  it "installs no plugin without a terminal, under sudo or when told not to" do
    with_project do |root|
      publish(root, help: PLUGIN_HELP)
      write_hosts(root)
      install(root, command: NO_TERMINAL)[0].should be_true
      { {"SUDO_USER" => "someone"}, {"PACKAGER_PLUGINS" => "no"} }.each do |environment|
        success, output = install(root, environment, IN_TERMINAL, "y\ny\n")
        success.should be_true
        output.should_not contain("Install the packager plugin")
      end
      installed_plugins(root).should be_empty
    end
  end

  it "installs the plugins of a fork without asking when told to" do
    with_project do |root|
      publish(root, help: PLUGIN_HELP)
      write_hosts(root)
      success, _ = install(root, {"PACKAGER_PLUGINS" => "yes", "PACKAGER_REPOSITORY" => "me/fork"}, NO_TERMINAL)
      success.should be_true
      installed_plugins(root).should eq([
        "claude plugin install packager --marketplace me/fork",
        "pi install git:github.com/me/fork",
      ])
    end
  end

  it "offers no plugin with a release that is too old for it" do
    with_project do |root|
      publish(root)
      write_hosts(root)
      success, output = install(root, command: IN_TERMINAL, input: "y\ny\n")
      success.should be_true
      output.should_not contain("plugin")
      success, output = install(root, {"PACKAGER_PLUGINS" => "yes"}, NO_TERMINAL)
      success.should be_true
      output.should contain("packager v1.2.3 is too old for the agent plugin")
      installed_plugins(root).should be_empty
    end
  end

  it "keeps packager installed when a plugin cannot be" do
    with_project do |root|
      publish(root, help: PLUGIN_HELP)
      write_hosts(root, status: 1)
      success, output = install(root, {"PACKAGER_PLUGINS" => "yes"}, NO_TERMINAL)
      success.should be_true
      output.should contain("its Claude Code plugin is not. To try again: #{CLAUDE_INSTALL}")
      output.should contain("its pi plugin is not. To try again: #{PI_INSTALL}")
      File.exists?(File.join(root, "home/.local/bin/packager")).should be_true
    end
  end
end
