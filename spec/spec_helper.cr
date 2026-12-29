require "spec"
require "file_utils"
require "random/secure"
require "../src/packager/api"

# Keeps the specs, and the programs they start, away from the user's configuration.
ENV["XDG_CONFIG_HOME"] = File.join(Dir.tempdir, "packager-spec-config-#{Random::Secure.hex(8)}")
Spec.after_suite { FileUtils.rm_rf(ENV["XDG_CONFIG_HOME"]) }

class FakePrompter
  include Packager::Prompter

  def initialize(@answers : Array(String), @selection : Array(String), @confirmations : Array(Bool))
  end

  def ask(label : String, value : String = "", placeholder : String = "") : String
    @answers.shift
  end

  def choose(label : String, options : Array(String), selected : Array(String)) : Array(String)
    @selection
  end

  def confirm(label : String, default : Bool = false) : Bool
    @confirmations.shift
  end
end

def with_project(& : String ->)
  root = File.join(Dir.tempdir, "packager-spec-#{Random::Secure.hex(8)}")
  Dir.mkdir_p(root)
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

def write_manifest(root : String, formats = ["tar.gz", "zip", "run"], bundle = true) : Nil
  manifest = Packager::Manifest.new("demo", "1.2.0")
  manifest.description = "Spec package"
  manifest.formats = formats
  manifest.files = ["bin/**", "assets/**", "README.md"]
  manifest.entrypoint = "bin/demo"
  manifest.dependencies.bundle = bundle
  manifest.dependencies.files = [
    Packager::Manifest::Mapping.new("vendor/example", "lib/example"),
  ]
  manifest.installer.prefix = "/opt/démö's files"
  File.write(File.join(root, "packager.json"), manifest.to_pretty_json + '\n')
end

# Creates a project whose actions run the given shell scripts.
def create_action_project(root : String, pre : String? = nil, post : String? = nil, files : Array(String)? = nil) : Nil
  create_project(root)
  write_manifest(root, formats: ["tar.gz"])
  path = File.join(root, "packager.json")
  manifest = Packager::Manifest.from_json(File.read(path))
  manifest.actions.pre_packaging = [["sh", "-c", pre]] if pre
  manifest.actions.post_packaging = [["sh", "-c", post]] if post
  manifest.files = files if files
  File.write(path, manifest.to_pretty_json + '\n')
end

# Returns the project behind a git remote *url*, or `nil` if its server takes no commit statuses.
def adapter_for(url : String) : Packager::Forge::Adapter?
  Packager::Forge.adapter?(*Packager::HostResolver.resolve(url))
end

# Runs the CLI outside of any CI job unless *environment* says otherwise.
def run_cli(args : Array(String), environment = {} of String => String) : {Int32, String, String}
  output = IO::Memory.new
  errors = IO::Memory.new
  status = 0
  with_environment({"GITHUB_ACTIONS" => "false", "GITLAB_CI" => "false"}.merge(environment)) { status = Packager::CLI.new(args, output, errors).run }
  {status, output.to_s, errors.to_s}
end

def with_environment(values : Hash(String, String), &)
  previous = values.keys.to_h { |key| {key, ENV[key]?} }
  values.each do |key, value|
    if value
      ENV[key] = value
    else
      ENV.delete(key)
    end
  end
  yield
ensure
  previous.try &.each do |key, value|
    if value
      ENV[key] = value
    else
      ENV.delete(key)
    end
  end
end

def create_project(root : String) : Nil
  Dir.mkdir_p(File.join(root, "bin"))
  Dir.mkdir_p(File.join(root, "assets"))
  Dir.mkdir_p(File.join(root, "vendor/example"))
  File.write(File.join(root, "bin/demo"), "#!/bin/sh\necho packaged\n")
  File.chmod(File.join(root, "bin/demo"), 0o755)
  File.write(File.join(root, "assets/data.txt"), "asset\n")
  File.write(File.join(root, "README.md"), "# Demo\n")
  File.write(File.join(root, "vendor/example/library.txt"), "dependency\n")
  write_manifest(root)
end

# Writes a manifest called demo 1.2.0 whose workflows are given as YAML in *workflows*.
def create_workflow_project(root : String, workflows : String) : Nil
  File.write(File.join(root, "README.md"), "demo\n")
  File.write(File.join(root, "packager.yml"), "name: demo\nversion: 1.2.0\nfiles: [README.md]\nworkflows:\n#{workflows.gsub(/^/m, "  ")}\n")
end

# Runs git in *root* without the user's configuration, hooks or signing.
def git(root : String, *arguments : String) : String
  output = IO::Memory.new
  errors = IO::Memory.new
  identity = ["-c", "user.name=Spec", "-c", "user.email=spec@example.invalid"]
  status = Process.run(
    "git", identity + arguments.to_a,
    chdir: root,
    env: {"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_SYSTEM" => "/dev/null"},
    output: output, error: errors
  )
  raise "git #{arguments.join(' ')}: #{errors}" unless status.success?
  output.to_s.strip
end

def commit_all(root : String) : String
  git(root, "init", "--quiet") unless Dir.exists?(File.join(root, ".git"))
  git(root, "add", "--all")
  git(root, "commit", "--quiet", "--message", "snapshot")
  git(root, "rev-parse", "HEAD")
end

# Returns whether the process *pid* is still running.
def alive?(pid : Int64) : Bool
  stat = File.read("/proc/#{pid}/stat")
  # The state follows the parenthesized program name; a zombie is already dead.
  stat[(stat.rindex!(')') + 2)..].char_at(0) != 'Z'
rescue File::Error
  false
end

# Creates an executable *command* in *root* that logs its arguments and then runs *body*; returns the environment that selects it.
def fake_command(root : String, command : String, body : String) : Hash(String, String)
  directory = File.join(root, "fake-bin")
  Dir.mkdir_p(directory)
  script = File.join(directory, command)
  File.write(script, "#!/bin/sh\necho \"$*\" >> '#{root}/#{command}.log'\n#{body}\n")
  File.chmod(script, 0o755)
  {
    "PATH"              => "#{directory}:#{ENV["PATH"]}",
    "GIT_CONFIG_GLOBAL" => "/dev/null",
    "GIT_CONFIG_SYSTEM" => "/dev/null",
    "GITHUB_ACTIONS"    => "false",
  }
end

# Returns whether the block becomes true within *limit*.
def eventually(limit = 5.seconds, & : -> Bool) : Bool
  (limit / 20.milliseconds).to_i.times do
    return true if yield
    sleep 20.milliseconds
  end
  false
end

# Returns the process ID that a step wrote to *path*.
def step_pid(path : String) : Int64
  written = eventually(20.seconds) { File.exists?(path) && File.read(path).ends_with?('\n') }
  fail "no step wrote #{path}" unless written
  File.read(path).to_i64
end

# Waits for *process*, and kills it when it does not end in time.
def finish(process : Process, limit = 20.seconds) : Process::Status
  finished = Channel(Process::Status).new(1)
  spawn { finished.send(process.wait) }
  select
  when status = finished.receive
    status
  when timeout(limit)
    process.signal(Signal::KILL)
    fail "the process did not end within #{limit}"
  end
end
