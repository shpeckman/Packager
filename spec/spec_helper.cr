require "spec"
require "file_utils"
require "random/secure"
require "../src/packager/api"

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
