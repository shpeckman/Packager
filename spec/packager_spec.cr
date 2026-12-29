require "./spec_helper"

describe Packager do
  it "embeds the version declared in shard.yml" do
    version = YAML.parse(File.read("shard.yml"))["version"].as_s
    Packager::VERSION.should eq(version)
  end

  it "builds reproducible archives and an installer with bundled dependencies" do
    with_project do |root|
      create_project(root)
      first = Packager::Builder.new(root).build
      first_digests = first.map(&.sha256)
      first.map(&.format).should eq(["tar.gz", "zip", "run"])

      second = Packager::Builder.new(root).build
      second.map(&.sha256).should eq(first_digests)

      first.each do |artifact|
        Packager::Artifact.verify(artifact.path).should be_true
        Packager::Artifact.inspect(artifact.path).sha256.should eq(artifact.sha256)
      end

      listing = Packager::Artifact.inspect(first[0].path).entries
      listing.should contain("./bin/demo")
      listing.should contain("./lib/example/library.txt")
      listing.should_not contain("./packager.json")

      installer = first.find! { |artifact| artifact.format == "run" }.path
      File.chmod(installer, 0o644)
      Packager::Artifact.verify(installer).should be_true
      File.chmod(installer, 0o755)
      prefix = File.join(root, "installed prefix")
      Packager::Executor.run!(installer, ["--prefix", prefix])
      File.read(File.join(prefix, "assets/data.txt")).should eq("asset\n")
      File.read(File.join(prefix, "lib/example/library.txt")).should eq("dependency\n")
      File.info(File.join(prefix, "bin/demo")).permissions.owner_execute?.should be_true
      Packager::Executor.run!(File.join(prefix, "bin/demo"), [] of String).should eq("packaged\n")
    end
  end

  it "excludes a custom output directory from recursive file selection" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz"])
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.files = ["**"]
      File.write(path, manifest.to_pretty_json + '\n')

      first = Packager::Builder.new(root, output: "release").build.first
      second = Packager::Builder.new(root, output: "release").build.first
      second.sha256.should eq(first.sha256)
      Packager::Artifact.inspect(first.path).entries.any?(&.includes?("release/")).should be_false
    end
  end

  it "rejects the project root as output directory" do
    with_project do |root|
      create_project(root)
      expect_raises(Packager::Error, "output directory must not be the project root") do
        Packager::Builder.new(root, output: ".")
      end
    end
  end

  it "normalizes modes and ignores dependency mappings when bundling is disabled" do
    with_project do |root|
      create_project(root)
      File.chmod(File.join(root, "README.md"), 0o777)
      write_manifest(root, formats: ["tar.gz"], bundle: false)
      artifact = Packager::Builder.new(root).build.first
      listing = Packager::Artifact.inspect(artifact.path).entries
      listing.should_not contain("./lib/example/library.txt")
      verbose = Packager::Executor.run!("tar", ["-tvzf", artifact.path])
      verbose.should contain("-rwxr-xr-x")
      verbose.should contain("-rw-r--r--")
      verbose.should_not contain("lib/example")
    end
  end

  it "rejects dependency traversal and symbolic links" do
    with_project do |root|
      create_project(root)
      manifest = Packager::Manifest.new("demo", "1.0.0")
      manifest.files = ["README.md"]
      manifest.dependencies.bundle = true
      manifest.dependencies.files = [Packager::Manifest::Mapping.new("../outside", "lib/outside")]
      expect_raises(Packager::Error, "dependency source must not contain") do
        manifest.validate!
      end

      write_manifest(root, formats: ["tar.gz"], bundle: false)
      File.symlink(File.join(root, "README.md"), File.join(root, "assets/link"))
      expect_raises(Packager::Error, "symbolic links are not supported") do
        Packager::Builder.new(root).build
      end
    end
  end

  it "rejects unknown manifest keys" do
    with_project do |root|
      create_project(root)
      path = File.join(root, "packager.json")
      json = File.read(path).gsub("\"description\"", "\"descripton\"")
      File.write(path, json)
      expect_raises(Packager::Error, "invalid manifest") do
        Packager::Builder.new(root)
      end
    end
  end

  it "detects checksum sidecar mismatches" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz"])
      artifact = Packager::Builder.new(root).build.first
      File.write(artifact.path + ".sha256", "#{"0" * 64}  #{File.basename(artifact.path)}\n")
      expect_raises(Packager::Error, "checksum mismatch") do
        Packager::Artifact.verify(artifact.path)
      end
    end
  end

  it "rejects symlinked ancestors for project files and dependencies" do
    with_project do |outer|
      root = File.join(outer, "project")
      outside = File.join(outer, "outside")
      Dir.mkdir_p(root)
      Dir.mkdir_p(outside)
      create_project(root)
      File.write(File.join(outside, "secret.txt"), "secret\n")
      File.symlink(outside, File.join(root, "linked"))

      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz"]
      manifest.files = ["linked/secret.txt"]
      manifest.entrypoint = nil
      manifest.dependencies.bundle = false
      File.write(path, manifest.to_pretty_json + '\n')
      expect_raises(Packager::Error, "symbolic links are not supported") do
        Packager::Builder.new(root).build
      end

      manifest.files = ["README.md"]
      manifest.dependencies.bundle = true
      manifest.dependencies.files = [Packager::Manifest::Mapping.new("linked/secret.txt", "lib/secret.txt")]
      File.write(path, manifest.to_pretty_json + '\n')
      expect_raises(Packager::Error, "symbolic links are not supported") do
        Packager::Builder.new(root).build
      end
    end
  end

  it "excludes direct descendants of excluded directories and hidden matches" do
    with_project do |root|
      create_project(root)
      Dir.mkdir_p(File.join(root, "private"))
      Dir.mkdir_p(File.join(root, ".cache"))
      File.write(File.join(root, "private/key.txt"), "private\n")
      File.write(File.join(root, ".cache/hidden.tmp"), "hidden\n")
      File.write(File.join(root, ".root.tmp"), "hidden\n")
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz"]
      manifest.files = ["README.md", "private/key.txt", "**/*.tmp"]
      manifest.excludes += ["private", "**/*.tmp"]
      manifest.entrypoint = nil
      manifest.dependencies.bundle = false
      File.write(path, manifest.to_pretty_json + '\n')

      entries = Packager::Artifact.inspect(Packager::Builder.new(root).build.first.path).entries
      entries.should contain("./README.md")
      entries.any? { |entry| entry.includes?("private") || entry.ends_with?(".tmp") }.should be_false
    end
  end

  it "does not overwrite files through pre-existing installer symlinks" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      prefix = File.join(root, "prefix")
      outside = File.join(root, "outside")
      Dir.mkdir_p(File.join(prefix, "bin"))
      Dir.mkdir_p(outside)
      victim = File.join(outside, "victim")
      File.write(victim, "unchanged\n")
      File.symlink(victim, File.join(prefix, "bin/demo"))
      expect_raises(Packager::Error, "destination contains a symbolic link") do
        Packager::Executor.run!(installer, ["--prefix", prefix])
      end
      File.read(victim).should eq("unchanged\n")
      File.delete(File.join(prefix, "bin/demo"))
      Packager::Executor.run!(installer, ["--prefix", prefix])
      File.read(File.join(prefix, "bin/demo")).should contain("echo packaged")

      FileUtils.rm_rf(File.join(prefix, "assets"))
      File.symlink(outside, File.join(prefix, "assets"))
      expect_raises(Packager::Error, "destination contains a symbolic link") do
        Packager::Executor.run!(installer, ["--prefix", prefix])
      end
      File.read(victim).should eq("unchanged\n")
      Dir.children(outside).should eq(["victim"])
    end
  end

  it "replaces existing files only with --force" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      prefix = File.join(root, "prefix")
      Dir.mkdir_p(File.join(prefix, "bin"))
      File.write(File.join(prefix, "README.md"), "another program\n")
      File.write(File.join(prefix, "bin/other"), "unrelated\n")

      result = Packager::Executor.run(installer, ["--prefix", prefix])
      result.status.exit_code.should eq(1)
      result.combined.should contain("these files already exist:\n  #{prefix}/README.md\nNothing was installed.")
      result.combined.should_not contain("bin/other")
      File.read(File.join(prefix, "README.md")).should eq("another program\n")
      Dir.children(prefix).sort.should eq(["README.md", "bin"])

      Packager::Executor.run!(installer, ["--force", "--prefix", prefix])
      File.read(File.join(prefix, "README.md")).should eq(File.read(File.join(root, "README.md")))
      File.read(File.join(prefix, "bin/other")).should eq("unrelated\n")
    end
  end

  it "reports files and directories in each other's place" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path

      prefix = File.join(root, "file-for-directory")
      Dir.mkdir_p(prefix)
      File.write(File.join(prefix, "assets"), "a file\n")
      expect_raises(Packager::Error, "  #{prefix}/assets\n") do
        Packager::Executor.run!(installer, ["--prefix", prefix])
      end
      Packager::Executor.run!(installer, ["--prefix", prefix, "--force"])
      File.file?(File.join(prefix, "assets/data.txt")).should be_true

      prefix = File.join(root, "directory-for-file")
      Dir.mkdir_p(File.join(prefix, "README.md/kept"))
      expect_raises(Packager::Error, "a directory is in the place of a packaged file: #{prefix}/README.md") do
        Packager::Executor.run!(installer, ["--prefix", prefix, "--force"])
      end
      Dir.children(prefix).should eq(["README.md"])
    end
  end

  it "leaves existing directories as they are" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path

      prefix = File.join(root, "prefix")
      existing = File.join(prefix, "assets")
      Dir.mkdir_p(existing)
      File.write(File.join(existing, "private"), "mine\n")
      File.chmod(existing, 0o700)
      Packager::Executor.run!(installer, ["--prefix", prefix])
      File.info(existing).permissions.value.should eq(0o700)
      File.info(File.join(prefix, "lib/example")).permissions.value.should eq(0o755)
      File.file?(File.join(existing, "data.txt")).should be_true
    end
  end

  it "installs nothing when a directory is not writable" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path

      prefix = File.join(root, "prefix")
      existing = File.join(prefix, "lib")
      Dir.mkdir_p(existing)
      File.chmod(existing, 0o555)
      # Root can write anywhere.
      next if File::Info.writable?(existing)
      expect_raises(Packager::Error, "cannot write to #{existing}; rerun with suitable permissions") do
        Packager::Executor.run!(installer, ["--prefix", prefix])
      end
      Dir.children(prefix).should eq(["lib"])
    end
  end

  it "rejects a symbolic link as installer prefix" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path

      Dir.mkdir_p(File.join(root, "real"))
      link = File.join(root, "link")
      File.symlink("real", link)
      {link, "#{link}/", "#{link}//"}.each do |prefix|
        expect_raises(Packager::Error, /installation prefix must not be a symbolic link: #{Regex.escape(link)}\z/) do
          Packager::Executor.run!(installer, ["--prefix", prefix])
        end
      end
      Dir.children(File.join(root, "real")).should be_empty
    end
  end

  it "checks installer paths with unusual names" do
    with_project do |root|
      create_project(root)
      names = [
        "é ü.txt", "back\\slash\\n.txt", " leading and trailing ", "$HOME `id` 'x' \"y\".txt", "-n",
        "__PACKAGER_PAYLOAD_BELOW__", "__PACKAGER_ENTRIES_END__", "tail -n +__PAYLOAD_LINE__ \"$0\"", "star *",
      ]
      names.each { |name| File.write(File.join(root, "assets", name), "packaged\n") }
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      Packager::Artifact.verify(installer)
      prefix = File.join(root, "prefix")
      Packager::Executor.run!(installer, ["--prefix", prefix])
      names.each { |name| File.read(File.join(prefix, "assets", name)).should eq("packaged\n") }

      Packager::Executor.run!(installer, ["--prefix", prefix])
      names.each { |name| File.write(File.join(prefix, "assets", name), "edited\n") }
      result = Packager::Executor.run(installer, ["--prefix", prefix])
      result.status.exit_code.should eq(1)
      names.each { |name| result.combined.should contain("  #{prefix}/assets/#{name}\n") }
      names.each { |name| File.read(File.join(prefix, "assets", name)).should eq("edited\n") }

      victim = File.join(root, "victim")
      File.write(victim, "unchanged\n")
      linked = File.join(prefix, "assets/é ü.txt")
      File.delete(linked)
      File.symlink(victim, linked)
      expect_raises(Packager::Error, "destination contains a symbolic link: #{linked}") do
        Packager::Executor.run!(installer, ["--prefix", prefix, "--force"])
      end
      File.read(victim).should eq("unchanged\n")
    end
  end

  it "ignores hostile archiver environments and timezone changes" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz", "zip", "run"])
      baseline = Packager::Builder.new(root).build.map(&.sha256)
      environment = {
        "TAR_OPTIONS" => "--no-recursion",
        "GZIP"        => "-9",
        "ZIPOPT"      => "-0",
        "UNZIP"       => "-q",
        "ZIPINFO"     => "-q",
        "TZ"          => "Pacific/Kiritimati",
      }
      with_environment(environment) do
        Packager::Builder.new(root).build.map(&.sha256).should eq(baseline)
      end
      with_environment({"TZ" => "America/New_York"}) do
        Packager::Builder.new(root).build.map(&.sha256).should eq(baseline)
      end
    end
  end

  it "supports glob metacharacters in the project root" do
    with_project do |outer|
      root = File.join(outer, "project[1]")
      Dir.mkdir_p(root)
      create_project(root)
      write_manifest(root, formats: ["tar.gz", "zip"])
      artifacts = Packager::Builder.new(root).build
      artifacts.each do |artifact|
        Packager::Artifact.inspect(artifact.path).entries.any? { |entry| entry.includes?("bin/demo") }.should be_true
      end
    end
  end

  it "preserves empty directories in every artifact and installation" do
    with_project do |root|
      create_project(root)
      Dir.mkdir_p(File.join(root, "assets/empty/nested"))
      artifacts = Packager::Builder.new(root).build
      artifacts.each do |artifact|
        entries = Packager::Artifact.inspect(artifact.path).entries
        entries.any? { |entry| entry.ends_with?("assets/empty/") }.should be_true
        entries.any? { |entry| entry.ends_with?("assets/empty/nested/") }.should be_true
      end

      prefix = File.join(root, "empty-prefix")
      installer = artifacts.find! { |artifact| artifact.format == "run" }.path
      Packager::Executor.run!(installer, ["--prefix", prefix])
      File.directory?(File.join(prefix, "assets/empty/nested")).should be_true
    end
  end

  it "runs actions around packaging with artifact environment" do
    with_project do |root|
      create_project(root)
      Dir.mkdir_p(File.join(root, "scripts"))
      script = File.join(root, "scripts/action.sh")
      File.write(script, <<-SH
        #!/bin/sh
        set -eu
        [ -d "$PACKAGER_OUTPUT" ]
        printf '%s|%s|%s|%s\n' "$PACKAGER_PHASE" "$1" "$PACKAGER_NAME" "$PACKAGER_VERSION" >> "$PACKAGER_PROJECT/actions.log"
        if [ "$PACKAGER_PHASE" = pre-packaging ]; then
          [ -z "$PACKAGER_ARTIFACTS" ]
          if [ "$1" = generate ]; then
            printf 'generated\n' > "$PACKAGER_PROJECT/assets/generated.txt"
          fi
        else
          [ -n "$PACKAGER_ARTIFACTS" ]
          printf '%s\n' "$PACKAGER_ARTIFACTS" > "$PACKAGER_PROJECT/artifacts.log"
          for artifact in $PACKAGER_ARTIFACTS; do
            [ -f "$artifact.sha256" ]
          done
        fi
        SH
      )
      File.chmod(script, 0o755)
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz", "zip"]
      manifest.actions.pre_packaging = [["scripts/action.sh", "generate"], ["scripts/action.sh", "audit"]]
      manifest.actions.post_packaging = [["scripts/action.sh", "publish"]]
      File.write(path, manifest.to_pretty_json + '\n')

      output = IO::Memory.new
      artifacts = Packager::Builder.new(root, stdout: output).build
      Packager::Artifact.inspect(artifacts[0].path).entries.should contain("./assets/generated.txt")
      File.read_lines(File.join(root, "actions.log")).should eq([
        "pre-packaging|generate|demo|1.2.0",
        "pre-packaging|audit|demo|1.2.0",
        "post-packaging|publish|demo|1.2.0",
      ])
      File.read_lines(File.join(root, "artifacts.log")).should eq(artifacts.map(&.path))
      output.to_s.should contain("pre-packaging action 1/2")
      output.to_s.should contain("post-packaging action 1/1")
    end
  end

  it "stops on action failures and preserves artifacts after post failures" do
    with_project do |root|
      create_project(root)
      Dir.mkdir_p(File.join(root, "scripts"))
      script = File.join(root, "scripts/action.sh")
      File.write(script, <<-SH
        #!/bin/sh
        set -eu
        printf '%s\n' "$1" >> "$PACKAGER_PROJECT/attempts.log"
        if [ "$1" = fail ]; then
          echo action-failure >&2
          exit 23
        fi
        SH
      )
      File.chmod(script, 0o755)
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz"]
      manifest.actions.pre_packaging = [["scripts/action.sh", "fail"], ["scripts/action.sh", "later"]]
      File.write(path, manifest.to_pretty_json + '\n')

      errors = IO::Memory.new
      expect_raises(Packager::Error, "pre-packaging action 1 failed with status 23") do
        Packager::Builder.new(root, stdout: IO::Memory.new, stderr: errors).build
      end
      File.read_lines(File.join(root, "attempts.log")).should eq(["fail"])
      File.exists?(File.join(root, "dist/demo-1.2.0.tar.gz")).should be_false
      errors.to_s.should contain("action-failure")

      manifest.actions.pre_packaging = [] of Array(String)
      manifest.actions.post_packaging = [["scripts/action.sh", "fail"]]
      File.write(path, manifest.to_pretty_json + '\n')
      expect_raises(Packager::Error, "post-packaging action 1 failed with status 23") do
        Packager::Builder.new(root, stdout: IO::Memory.new, stderr: errors).build
      end
      File.exists?(File.join(root, "dist/demo-1.2.0.tar.gz")).should be_true
      File.exists?(File.join(root, "dist/demo-1.2.0.tar.gz.sha256")).should be_true

      manifest.actions.pre_packaging = [[] of String]
      expect_raises(Packager::Error, "actions must not contain empty commands") do
        manifest.validate!
      end
    end
  end

  it "builds an interactive manifest through a prompt provider" do
    prompt = FakePrompter.new(
      ["demo", "2.0.0", "Demo package", "MIT", "bin/demo", "vendor/example", "lib/example", "/opt/demo", "shards", "build", "--release", "", "scripts/sign-artifacts", "dist packages", ""],
      ["tar.gz", "run"],
      [true, false, true, false, false]
    )
    manifest = Packager::InteractiveInit.new(prompt).manifest("default", "0.1.0")
    manifest.name.should eq("demo")
    manifest.version.should eq("2.0.0")
    manifest.files.should eq(["bin/**", "lib/**", "share/**", "assets/**"])
    manifest.description.should eq("Demo package")
    manifest.license.should eq("MIT")
    manifest.formats.should eq(["tar.gz", "run"])
    manifest.entrypoint.should eq("bin/demo")
    manifest.dependencies.bundle.should be_true
    manifest.dependencies.files.map(&.source).should eq(["vendor/example"])
    manifest.dependencies.files.map(&.destination).should eq(["lib/example"])
    manifest.installer.prefix.should eq("/opt/demo")
    manifest.actions.pre_packaging.should eq([["shards", "build", "--release"]])
    manifest.actions.post_packaging.should eq([["scripts/sign-artifacts", "dist packages"]])
    manifest.validate!
  end

  it "builds from an auto-discovered packager.yml" do
    with_project do |root|
      create_project(root)
      File.delete(File.join(root, "packager.json"))
      Dir.mkdir_p(File.join(root, "scripts"))
      script = File.join(root, "scripts/generate.sh")
      File.write(script, "#!/bin/sh\nprintf 'yaml-generated\\n' > assets/yaml.txt\n")
      File.chmod(script, 0o755)
      File.write(File.join(root, "packager.yml"), <<-YAML
        name: yaml-demo
        version: 1.0.0
        formats: [tar.gz]
        files: [README.md, assets/**]
        actions:
          pre-packaging:
            - [scripts/generate.sh]
        YAML
      )
      artifact = Packager::Builder.new(root).build.first
      File.basename(artifact.path).should eq("yaml-demo-1.0.0.tar.gz")
      entries = Packager::Artifact.inspect(artifact.path).entries
      entries.should contain("./README.md")
      entries.should contain("./assets/yaml.txt")
    end
  end

  it "requires --config when JSON and YAML manifests coexist" do
    with_project do |root|
      create_project(root)
      File.write(File.join(root, "packager.yml"), <<-YAML
        name: yaml-demo
        version: 1.0.0
        formats: [tar.gz]
        files: [README.md]
        YAML
      )
      expect_raises(Packager::Error, "multiple manifests found") do
        Packager::Builder.new(root)
      end
      artifact = Packager::Builder.new(root, config: "packager.yml").build.first
      File.basename(artifact.path).should eq("yaml-demo-1.0.0.tar.gz")
    end
  end

  it "rewrites an existing YAML manifest as YAML during init" do
    with_project do |root|
      File.write(File.join(root, "packager.yml"), "name: old\nversion: 0.1.0\nfiles: [README.md]\n")
      status = Packager::CLI.new(["init", root, "--force", "--no-interactive", "--name", "yaml-init"], IO::Memory.new, IO::Memory.new).run
      status.should eq(0)
      File.exists?(File.join(root, "packager.json")).should be_false
      document = YAML.parse(File.read(File.join(root, "packager.yml")))
      document["name"].as_s.should eq("yaml-init")
      document["formats"].as_a.map(&.as_s).should eq(["tar.gz", "zip", "run"])
    end
  end

  it "exports a schema that accepts minimal manifests and $schema references" do
    with_project do |root|
      create_project(root)
      File.write(File.join(root, "packager.json"), <<-JSON
        {
          "$schema": "./packager.schema.json",
          "name": "demo",
          "version": "1.2.0",
          "files": ["README.md"]
        }
        JSON
      )
      artifact = Packager::Builder.new(root).build.first
      Packager::Artifact.inspect(artifact.path).entries.should contain("./README.md")

      output = IO::Memory.new
      status = Packager::CLI.new(["schema"], output, IO::Memory.new).run
      status.should eq(0)
      schema = JSON.parse(output.to_s)
      schema["$schema"].as_s.should eq(Packager::ManifestSchema::DIALECT)
      schema["required"].as_a.map(&.as_s).should eq(["name", "version"])
      Packager::ManifestSchema.validate(JSON.parse(File.read(File.join(root, "packager.json")))).should be_empty
    end
  end

  it "reports aggregated JSON Schema violations" do
    with_project do |root|
      create_project(root)
      File.write(File.join(root, "packager.json"), %({"name":7,"version":"1.0.0","files":[],"formats":["bogus"],"actions":{"pre-packaging":[[]]}}))
      error = expect_raises(Packager::Error, "invalid manifest") do
        Packager::Builder.new(root)
      end
      message = error.message.not_nil!
      message.should contain("/name")
      message.should contain("/files")
      message.should contain("/formats/0")
      message.should contain("/actions/pre-packaging/0")
    end
  end

  it "accepts null only for fields without a default value" do
    fields = {
      "repository"   => true,
      "entrypoint"   => true,
      "description"  => false,
      "files"        => false,
      "dependencies" => false,
      "workflows"    => false,
    }
    fields.each do |field, accepted|
      document = JSON.parse({"name" => "demo", "version" => "1.0.0", field => nil}.to_json)
      Packager::ManifestSchema.validate(document).empty?.should eq(accepted)
    end

    steps = [{run: ["true"], env: nil}]
    document = JSON.parse({name: "demo", version: "1.0.0", workflows: {test: {steps: steps}}}.to_json)
    Packager::ManifestSchema.validate(document).should_not be_empty
  end

  it "names the accepted forms of a wrong repository" do
    with_project do |root|
      create_project(root)
      File.write(File.join(root, "packager.json"), %({"name":"demo","version":"1.0.0","files":["README.md"],"repository":"not a repo"}))
      expect_raises(Packager::Error, "repository must be written as OWNER/NAME") do
        Packager::Builder.new(root)
      end
    end
  end

  it "prints the embedded skill document through the CLI" do
    output = IO::Memory.new
    error = IO::Memory.new
    status = Packager::CLI.new(["skill"], output, error).run
    status.should eq(0)
    error.to_s.should be_empty
    output.to_s.should eq(Packager::SKILL)
    output.to_s.should contain("name: packager")
    output.to_s.should contain("packager build")
    output.to_s.should contain("pre-packaging")
  end

  it "initializes a manifest through the CLI" do
    with_project do |root|
      output = IO::Memory.new
      error = IO::Memory.new
      status = Packager::CLI.new(["init", root, "--name", "sample"], output, error).run
      status.should eq(0)
      error.to_s.should be_empty
      manifest = Packager::Manifest.from_json(File.read(File.join(root, "packager.json")))
      manifest.name.should eq("sample")
      manifest.formats.should eq(["tar.gz", "zip", "run"])
    end
  end

  it "maps existing documents below share/doc during init" do
    with_project do |root|
      create_project(root)
      File.delete?(File.join(root, "packager.json"))
      File.write(File.join(root, "README.md"), "readme\n")
      File.write(File.join(root, "LICENSE"), "license\n")
      status, _, errors = run_cli(["init", root, "--name", "sample"])
      errors.should be_empty
      status.should eq(0)
      manifest = Packager::Manifest.from_json(File.read(File.join(root, "packager.json")))
      manifest.files.should eq(["bin/**", "lib/**", "share/**", "assets/**"])
      manifest.dependencies.bundle.should be_true
      manifest.dependencies.files.map { |mapping| {mapping.source, mapping.destination} }.should eq([
        {"README.md", "share/doc/sample/README.md"},
        {"LICENSE", "share/doc/sample/LICENSE"},
      ])

      status, _, _ = run_cli(["build", root, "--format", "tar.gz"])
      status.should eq(0)
      listing = Packager::Executor.run!("tar", ["-tzf", File.join(root, "dist/sample-0.1.0.tar.gz")]).lines
      listing.should contain("./share/doc/sample/README.md")
      listing.should contain("./share/doc/sample/LICENSE")
      listing.should_not contain("./README.md")
      listing.should_not contain("./LICENSE")
    end
  end

  it "maps only documents that exist and are not selected yet during init" do
    with_project do |root|
      Dir.mkdir_p(File.join(root, "share/doc/sample"))
      File.write(File.join(root, "README.md"), "readme\n")
      File.write(File.join(root, "share/doc/sample/README.md"), "own\n")
      status, _, _ = run_cli(["init", root, "--name", "sample"])
      status.should eq(0)
      manifest = Packager::Manifest.from_json(File.read(File.join(root, "packager.json")))
      manifest.dependencies.bundle.should be_false
      manifest.dependencies.files.should be_empty
      run_cli(["build", root, "--format", "tar.gz"])[0].should eq(0)
    end
  end

  it "keeps prompted dependency mappings when it adds documents" do
    with_project do |root|
      File.write(File.join(root, "LICENSE"), "license\n")
      File.write(File.join(root, "README.md"), "readme\n")
      manifest = Packager::Manifest.new("sample", "1.0.0")
      manifest.dependencies.files << Packager::Manifest::Mapping.new("README.md", "docs/README.md")
      Packager::DefaultSelection.map_documents(manifest, root)
      manifest.dependencies.files.map(&.destination).should eq(["docs/README.md", "share/doc/sample/LICENSE"])
    end
  end

  # Each case: files of the project, a prompted mapping, and the documents expected in the package.
  {
    "a mapped directory supplies one" => {
      ["docs/README.md"], {"docs", "share/doc/sample"},
      ["./share/doc/sample/LICENSE", "./share/doc/sample/README.md"],
    },
    "a mapping of a parent directory supplies one" => {
      ["docs/sample/LICENSE"], {"docs", "share/doc"},
      ["./share/doc/sample/LICENSE", "./share/doc/sample/README.md"],
    },
    "a mapping puts a file in place of the directory" => {
      ["notes.txt"], {"notes.txt", "share/doc/sample"},
      ["./LICENSE", "./README.md", "./share/doc/sample"],
    },
    "a mapping lies below one" => {
      ["notes.txt"], {"notes.txt", "share/doc/sample/README.md/notes.txt"},
      ["./README.md", "./share/doc/sample/LICENSE", "./share/doc/sample/README.md/notes.txt"],
    },
    "the project has a file in place of the directory" => {
      ["share/doc/sample"], nil,
      ["./LICENSE", "./README.md", "./share/doc/sample"],
    },
  }.each do |description, (files, mapping, expected)|
    it "keeps the package buildable with documents when #{description}" do
      with_project do |root|
        (files + ["README.md", "LICENSE"]).each do |file|
          path = File.join(root, file)
          Dir.mkdir_p(File.dirname(path))
          File.write(path, "#{file}\n")
        end
        manifest = Packager::Manifest.new("sample", "1.0.0")
        manifest.formats = ["tar.gz"]
        manifest.files = Packager::DefaultSelection::FILES.dup
        if mapping
          manifest.dependencies.bundle = true
          manifest.dependencies.files << Packager::Manifest::Mapping.new(*mapping)
        end
        Packager::DefaultSelection.map_documents(manifest, root)
        File.write(File.join(root, "packager.json"), manifest.to_pretty_json)
        status, _, errors = run_cli(["build", root])
        errors.should be_empty
        status.should eq(0)
        listing = Packager::Executor.run!("tar", ["-tzf", File.join(root, "dist/sample-1.0.0.tar.gz")]).lines
        listing.reject(&.ends_with?('/')).select(/README|LICENSE|notes|sample$/).sort.should eq(expected)
      end
    end
  end

  it "maps a directory of licenses during init" do
    with_project do |root|
      Dir.mkdir_p(File.join(root, "LICENSE"))
      File.write(File.join(root, "LICENSE/MIT.txt"), "license\n")
      run_cli(["init", root, "--name", "sample"])[0].should eq(0)
      run_cli(["build", root, "--format", "tar.gz"])[0].should eq(0)
      listing = Packager::Executor.run!("tar", ["-tzf", File.join(root, "dist/sample-0.1.0.tar.gz")]).lines
      listing.should contain("./share/doc/sample/LICENSE/MIT.txt")
    end
  end

  it "aborts before creating the prefix when an installer payload is truncated" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      truncated = File.join(root, "truncated.run")
      bytes = Bytes.new(Packager::Installer.payload_offset(installer).to_i + 100)
      File.open(installer, "r") do |input|
        input.read_fully(bytes)
        File.open(truncated, "w") { |output| output.write(bytes) }
      end
      File.chmod(truncated, 0o755)
      prefix = File.join(root, "not-created")

      expect_raises(Packager::Error, "embedded archive is invalid") do
        Packager::Executor.run!(truncated, ["--prefix", prefix])
      end
      Dir.exists?(prefix).should be_false
    end
  end

  it "names a missing tool instead of blaming the installer archive" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      tools = File.join(root, "tools")
      Dir.mkdir(tools)
      %w(sh sed tail uname mktemp rm mkdir cat basename dirname grep).each do |tool|
        if path = Process.find_executable(tool)
          File.symlink(path, File.join(tools, tool))
        end
      end
      prefix = File.join(root, "not-created")

      error = IO::Memory.new
      status = Process.run(File.join(tools, "sh"), [installer, "--prefix", prefix],
        env: {"PATH" => tools}, error: error)
      status.success?.should be_false
      error.to_s.should contain("required tool not found: tar")
      error.to_s.should_not contain("embedded archive is invalid")
      Dir.exists?(prefix).should be_false
    end
  end

  it "installs stable file modes under a restrictive caller umask" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["run"])
      installer = Packager::Builder.new(root).build.first.path
      prefix = File.join(root, "umask-prefix")
      Packager::Executor.run!("sh", ["-c", "umask 077; exec \"$1\" --prefix \"$2\"", "sh", installer, prefix])

      (File.info(File.join(prefix, "bin/demo")).permissions.value & 0o777).should eq(0o755)
      (File.info(File.join(prefix, "README.md")).permissions.value & 0o777).should eq(0o644)
    end
  end

  it "atomically replaces a manifest symlink without modifying its target" do
    with_project do |root|
      target = File.join(root, "target.json")
      config = File.join(root, "packager.json")
      File.write(target, "do not replace\n")
      File.symlink(target, config)

      status = Packager::CLI.new(["init", root, "--force", "--no-interactive", "--name", "safe"], IO::Memory.new, IO::Memory.new).run
      status.should eq(0)
      File.read(target).should eq("do not replace\n")
      File.symlink?(config).should be_false
      Packager::Manifest.from_json(File.read(config)).name.should eq("safe")
    end
  end

  it "preserves existing manifest permissions during atomic replacement" do
    with_project do |root|
      config = File.join(root, "packager.json")
      File.write(config, "old\n")
      File.chmod(config, 0o600)

      status = Packager::CLI.new(["init", root, "--force", "--no-interactive"], IO::Memory.new, IO::Memory.new).run
      status.should eq(0)
      (File.info(config).permissions.value & 0o777).should eq(0o600)
    end
  end

  it "publishes no artifacts when a later format fails" do
    with_project do |root|
      create_project(root)
      formats = ["tar.gz", "zip"]
      original = Packager::Builder.new(root, formats: formats).build
      File.write(File.join(root, "README.md"), "# Changed\n")
      fake_bin = File.join(root, "fake-bin")
      Dir.mkdir_p(fake_bin)
      fake_zip = File.join(fake_bin, "zip")
      File.write(fake_zip, "#!/bin/sh\nexit 23\n")
      File.chmod(fake_zip, 0o755)

      with_environment({"PATH" => "#{fake_bin}:#{ENV["PATH"]}"}) do
        expect_raises(Packager::Error, "zip failed with status 23") do
          Packager::Builder.new(root, formats: formats).build
        end
      end

      original.each do |artifact|
        Packager::Checksum.file(artifact.path).should eq(artifact.sha256)
        Packager::Artifact.verify(artifact.path).should be_true
      end
      Dir.children(File.join(root, "dist")).none?(&.starts_with?(".packager-")).should be_true
    end
  end

  it "replaces existing artifact directories during publication" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz"])
      destination = File.join(root, "dist/demo-1.2.0.tar.gz")
      Dir.mkdir_p(File.join(destination, "nested"))
      File.write(destination + ".sha256", "stale\n")

      artifact = Packager::Builder.new(root).build.first
      File.file?(artifact.path).should be_true
      Packager::Artifact.verify(artifact.path).should be_true
    end
  end

  it "allows empty action arguments after a nonempty executable" do
    with_project do |root|
      create_project(root)
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz"]
      manifest.actions.pre_packaging = [["sh", "-c", "test \"$#\" -eq 1 && test -z \"$1\"", "sh", ""]]
      File.write(path, manifest.to_pretty_json + '\n')

      Packager::ManifestSchema.validate(Packager::ManifestFile.read(path)).should be_empty
      Packager::Artifact.verify(Packager::Builder.new(root).build.first.path).should be_true
    end
  end

  it "rejects file destinations that contain another file destination" do
    with_project do |root|
      create_project(root)
      path = File.join(root, "packager.json")
      manifest = Packager::Manifest.from_json(File.read(path))
      manifest.formats = ["tar.gz"]
      manifest.entrypoint = nil
      manifest.dependencies.files = [
        Packager::Manifest::Mapping.new("README.md", "collision"),
        Packager::Manifest::Mapping.new("assets/data.txt", "collision/nested"),
      ]
      File.write(path, manifest.to_pretty_json + '\n')

      expect_raises(Packager::Error, "file package path \"collision\" conflicts with nested path \"collision/nested\"") do
        Packager::Builder.new(root).build
      end
    end
  end

  it "supports strict checksum verification through the CLI" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz"])
      artifact = Packager::Builder.new(root).build.first
      sidecar = artifact.path + ".sha256"
      checksum = File.read(sidecar)
      File.delete(sidecar)

      status = Packager::CLI.new(["verify", artifact.path], IO::Memory.new, IO::Memory.new).run
      status.should eq(0)
      errors = IO::Memory.new
      status = Packager::CLI.new(["verify", artifact.path, "--require-checksum"], IO::Memory.new, errors).run
      status.should eq(1)
      errors.to_s.should contain("checksum sidecar not found")

      File.write(sidecar, checksum)
      status = Packager::CLI.new(["verify", artifact.path, "--require-checksum"], IO::Memory.new, IO::Memory.new).run
      status.should eq(0)
    end
  end

  it "writes JSON artifact inspection through the CLI" do
    with_project do |root|
      create_project(root)
      write_manifest(root, formats: ["tar.gz"])
      artifact = Packager::Builder.new(root).build.first
      output = IO::Memory.new
      status = Packager::CLI.new(["inspect", artifact.path, "--json"], output, IO::Memory.new).run

      status.should eq(0)
      document = JSON.parse(output.to_s)
      document["path"].as_s.should eq(artifact.path)
      document["bytes"].as_i64.should eq(artifact.bytes)
      document["sha256"].as_s.should eq(artifact.sha256)
      document["entries"].as_a.map(&.as_s).should contain("./bin/demo")
    end
  end

  it "redirects command stdout without losing stderr diagnostics" do
    output = IO::Memory.new
    result = Packager::Executor.run("sh", ["-c", "printf captured; printf diagnostic >&2"], output: output)
    result.status.success?.should be_true
    output.to_s.should eq("captured")
    result.errors.should eq("diagnostic")
  end

  it "checks a manifest without building" do
    with_project do |root|
      create_project(root)
      status, output, _ = run_cli(["check", root])
      status.should eq(0)
      output.should contain("package: demo 1.2.0")
      output.should contain("formats: tar.gz, zip, run")

      status, output, _ = run_cli(["check", root, "--json"])
      status.should eq(0)
      document = JSON.parse(output)
      document["name"].should eq("demo")
      document["version"].should eq("1.2.0")
      document["formats"].should eq(["tar.gz", "zip", "run"])
      File.same?(document["path"].as_s, File.join(root, "packager.json")).should be_true
      Dir.exists?(File.join(root, "dist")).should be_false

      File.write(File.join(root, "packager.json"), %({"name": "demo", "version": "1.2.0", "formats": ["rar"]}))
      status, _, errors = run_cli(["check", root])
      status.should eq(1)
      errors.should contain("invalid manifest")
    end
  end

  it "keeps stdout to one JSON document when build actions print" do
    with_project do |root|
      create_action_project(root, pre: "echo noise", post: "echo noise")
      status, output, errors = run_cli(["build", root, "--json"])
      status.should eq(0)
      errors.should contain("noise")
      document = JSON.parse(output)
      document["name"].as_s.should eq("demo")
      document["version"].as_s.should eq("1.2.0")
      artifact = document["artifacts"][0]
      artifact["format"].as_s.should eq("tar.gz")
      artifact["bytes"].as_i64.should eq(File.size(artifact["path"].as_s))
      artifact["sha256"].as_s.should eq(Packager::Checksum.file(artifact["path"].as_s))
    end
  end

  it "verifies several artifacts and reports every failure" do
    with_project do |root|
      create_project(root)
      paths = Packager::Builder.new(root).build.map(&.path)
      status, output, _ = run_cli(["verify"] + paths + ["--require-checksum"])
      status.should eq(0)
      paths.each { |path| output.should contain("valid: #{path}") }

      File.delete("#{paths[0]}.sha256")
      File.delete("#{paths[2]}.sha256")
      status, output, errors = run_cli(["verify"] + paths + ["--require-checksum"])
      status.should eq(1)
      output.should contain("valid: #{paths[1]}")
      errors.should contain("checksum sidecar not found: #{paths[0]}.sha256")
      errors.should contain("checksum sidecar not found: #{paths[2]}.sha256")

      File.write(paths[0], "broken")
      status, _, errors = run_cli(["verify", paths[0], paths[1]])
      status.should eq(1)
      errors.should contain("#{paths[0]}: ")
      errors.should_not contain(paths[1])
    end
  end

  it "accepts a CI tag with or without a leading v" do
    with_project do |root|
      create_action_project(root)
      ["1.2.0", "v1.2.0"].each do |tag|
        status, output, _ = run_cli(["ci", root, "--tag", tag])
        status.should eq(0)
        output.should contain("tag #{tag} matches version 1.2.0")
      end
    end
  end

  it "rejects a mismatched CI tag before running actions" do
    with_project do |root|
      create_action_project(root, pre: "touch ran")
      ["v1.2.1", "vv1.2.0", "main"].each do |tag|
        status, _, errors = run_cli(["ci", root, "--tag", tag])
        status.should eq(1)
        errors.should contain("does not match manifest version")
      end
      File.exists?(File.join(root, "ran")).should be_false
      Dir.exists?(File.join(root, "dist")).should be_false
    end
  end

  it "repeats only pre-packaging actions for the CI reproducibility check" do
    with_project do |root|
      create_action_project(root, pre: "echo pre >> actions.log", post: "echo post >> actions.log")
      status, output, _ = run_cli(["ci", root, "--reproducible"])
      status.should eq(0)
      output.should contain("reproducible: 1 artifacts match a second build")
      File.read_lines(File.join(root, "actions.log")).should eq(["pre", "pre", "post"])
      Dir.children(File.join(root, "dist")).sort.should eq(["demo-1.2.0.tar.gz", "demo-1.2.0.tar.gz.sha256"])
    end
  end

  it "keeps published artifacts out of the CI rebuild" do
    with_project do |root|
      create_action_project(root, files: ["**"])
      status, _, errors = run_cli(["ci", root, "--reproducible", "--output", "release"])
      errors.should eq("")
      status.should eq(0)
    end
  end

  it "fails CI on differing builds and skips post-packaging actions" do
    with_project do |root|
      create_action_project(root, pre: "echo change >> assets/data.txt", post: "touch published")
      status, _, errors = run_cli(["ci", root, "--reproducible"])
      status.should eq(1)
      errors.should contain("build is not reproducible")
      errors.should contain("tar.gz: first")
      File.exists?(File.join(root, "published")).should be_false
      File.exists?(File.join(root, "dist/demo-1.2.0.tar.gz")).should be_true
    end
  end

  it "fails CI when the rebuild changes a published artifact" do
    with_project do |root|
      create_action_project(root, pre: "for file in dist/*.tar.gz; do if test -f \"$file\"; then echo damage >> \"$file\"; fi; done")
      status, _, errors = run_cli(["ci", root, "--reproducible"])
      status.should eq(1)
      errors.should contain("published artifact changed during the rebuild")
    end
  end

  it "reports CI results to GitHub Actions" do
    with_project do |root|
      create_action_project(root, pre: "echo noise")
      outputs = File.join(root, "github-output")
      summary = File.join(root, "github-summary")
      File.write(outputs, "earlier=1\n")
      environment = {"GITHUB_ACTIONS" => "true", "GITHUB_OUTPUT" => outputs, "GITHUB_STEP_SUMMARY" => summary}
      status, output, _ = run_cli(["ci", root, "--json"], environment)
      status.should eq(0)
      artifact = JSON.parse(output)["artifacts"][0]

      lines = File.read_lines(outputs)
      lines[0].should eq("earlier=1")
      values = lines[1..].each_slice(3).to_h do |(header, value, delimiter)|
        name, _, expected = header.partition("<<")
        delimiter.should eq(expected)
        {name, value}
      end
      values.should eq({"name" => "demo", "version" => "1.2.0", "artifacts" => artifact["path"].as_s})
      File.read(summary).should contain("| `demo-1.2.0.tar.gz` | #{artifact["bytes"]} | `#{artifact["sha256"]}` |")
    end
  end

  it "annotates CI failures in GitHub Actions" do
    with_project do |root|
      create_action_project(root)
      environment = {"GITHUB_ACTIONS" => "true", "GITHUB_OUTPUT" => "", "GITHUB_STEP_SUMMARY" => ""}
      status, output, errors = run_cli(["ci", root, "--json", "--tag", "9%\n::warning::x"], environment)
      status.should eq(1)
      output.should eq("")
      reported = errors.lines.find!(&.starts_with?("::error title=packager::"))
      reported.should contain("9%25")
      errors.lines.any?(&.starts_with?("::warning")).should be_false

      log = IO::Memory.new
      Packager::Reporter::GitHub.new(log).error("50%\r\n::warning::x")
      log.to_s.should eq("::error title=packager::50%25%0D%0A::warning::x\n")
    end
  end

  it "runs needed workflows once in declared order" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        base: {steps: [{run: [sh, -c, "echo base >> log"]}]}
        lint: {needs: [base], steps: [{run: [sh, -c, "echo lint >> log"]}]}
        test: {needs: [base], steps: [{run: [sh, -c, "echo test >> log"]}]}
        all: {needs: [test, lint], steps: [{run: [sh, -c, "echo all >> log"]}]}
        YAML
      status, output, _ = run_cli(["run", "all", root])
      status.should eq(0)
      File.read(File.join(root, "log")).should eq("base\ntest\nlint\nall\n")
      output.should contain("workflow base step 1/1: \"sh\"")
    end
  end

  it "stops at the first failed workflow step" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        test:
          steps:
            - {name: Unit, run: [sh, -c, "exit 3"]}
            - {run: [touch, later]}
        release: {needs: [test], steps: [{run: [touch, released]}]}
        YAML
      status, _, errors = run_cli(["run", "release", root])
      status.should eq(1)
      errors.should contain("workflow test step 1/2 (Unit) failed with status 3: \"sh\" \"-c\" \"exit 3\"")
      File.exists?(File.join(root, "later")).should be_false
      File.exists?(File.join(root, "released")).should be_false
    end
  end

  it "reports workflow steps and actions killed by a signal" do
    with_project do |root|
      create_workflow_project(root, %(test: {steps: [{run: [sh, -c, "kill -9 $$"]}]}))
      status, _, errors = run_cli(["run", "test", root])
      status.should eq(1)
      errors.should contain("workflow test step 1/1 failed with signal KILL")
    end
    with_project do |root|
      create_action_project(root, pre: "kill -9 $$")
      status, _, errors = run_cli(["build", root])
      status.should eq(1)
      errors.should contain("pre-packaging action 1 failed with signal KILL")
    end
  end

  it "applies step environment over workflow environment" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        base: {env: {MODE: base}, steps: [{run: [sh, -c, "echo $MODE"]}]}
        test:
          needs: [base]
          env: {MODE: workflow, KEPT: "yes"}
          steps:
            - run: [sh, -c, "echo $MODE $KEPT $PACKAGER_NAME $PACKAGER_VERSION $PACKAGER_WORKFLOW $PACKAGER_PROJECT"]
              env: {MODE: step}
        YAML
      _, output, _ = run_cli(["run", "test", root])
      output.lines.should contain("base")
      output.lines.should contain("step yes demo 1.2.0 test #{File.realpath(root)}")
    end
  end

  it "runs workflow steps in a project directory" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        test: {steps: [{run: [mkdir, made]}, {run: [touch, here], directory: made}]}
        missing: {steps: [{run: [touch, here], directory: absent}]}
        YAML
      run_cli(["run", "test", root])[0].should eq(0)
      File.exists?(File.join(root, "made", "here")).should be_true
      status, _, errors = run_cli(["run", "missing", root])
      status.should eq(1)
      errors.should contain("workflow missing step 1/1 directory not found")
    end
  end

  it "previews and lists workflows without running them" do
    with_project do |root|
      create_workflow_project(root, <<-YAML)
        test: {description: Run specs, steps: [{run: [touch, ran]}]}
        release: {needs: [test], steps: [{run: [touch, ran], directory: sub}]}
        YAML
      run_cli(["run", "release", root, "--dry-run"]).should eq({0, "workflow test step 1/1: \"touch\" \"ran\"\nworkflow release step 1/1: \"touch\" \"ran\" (in sub)\n", ""})
      run_cli(["run", "--list", root]).should eq({0, "test     Run specs\nrelease\n", ""})

      status, output, _ = run_cli(["run", "--list", root, "--json"])
      status.should eq(0)
      test, release = JSON.parse(output).as_a
      test["name"].should eq("test")
      test["description"].should eq("Run specs")
      test["steps"][0]["run"].should eq(["touch", "ran"])
      release["name"].should eq("release")
      release["needs"].should eq(["test"])
      status, _, errors = run_cli(["run", "test", root, "--json"])
      status.should eq(1)
      errors.should contain("--json requires --list")
      File.exists?(File.join(root, "ran")).should be_false
    end
  end

  it "rejects invalid workflows before running anything" do
    step = "steps: [{run: [touch, ran]}]"
    {
      "a: {needs: [b], #{step}}\nb: {needs: [a], #{step}}"   => "workflow needs form a cycle: a -> b -> a",
      "a: {needs: [b], #{step}}"                             => "workflow \"a\" needs unknown workflow \"b\"",
      "a: {steps: []}"                                       => "steps",
      "a: {steps: [{run: []}]}"                              => "run",
      "a: {steps: [{run: [touch, ran], directory: ../out}]}" => "directory must not contain",
      "a: {env: {PACKAGER_NAME: x}, #{step}}"                => "PACKAGER_",
      "a: {steps: [{run: [touch, ran], uses: x}]}"           => "uses",
    }.each do |workflows, message|
      with_project do |root|
        create_workflow_project(root, workflows)
        {["check", root], ["run", "a", root]}.each do |args|
          status, _, errors = run_cli(args)
          status.should eq(1)
          errors.should contain(message)
        end
        File.exists?(File.join(root, "ran")).should be_false
      end
    end
  end

  it "requires a known workflow name" do
    with_project do |root|
      create_workflow_project(root, "test: {steps: [{run: [\"true\"]}]}")
      run_cli(["run", "nope", root])[2].should contain("unknown workflow \"nope\"")
      run_cli(["run"])[2].should contain("run requires a workflow name")
    end
  end

  it "runs packager steps with the running binary" do
    with_project do |root|
      create_workflow_project(root, "release: {steps: [{run: [packager, ci, --reproducible]}]}")
      fake = File.join(root, "fake-packager")
      File.write(fake, "#!/bin/sh\necho \"fake $*\"\n")
      File.chmod(fake, 0o755)
      output = IO::Memory.new
      manifest = Packager::ManifestFile.load(File.join(root, "packager.yml"))
      Packager::WorkflowRunner.new(root, manifest, output, output, packager: fake).run("release")
      output.to_s.should contain("fake ci --reproducible\n")
    end
  end

  it "groups workflow steps in GitHub Actions" do
    with_project do |root|
      create_workflow_project(root, "test: {steps: [{run: [echo, 100%]}, {run: [\"false\"]}]}")
      status, output, _ = run_cli(["run", "test", root], {"GITHUB_ACTIONS" => "true"})
      status.should eq(1)
      output.lines.should eq([
        "::group::workflow test step 1/2: \"echo\" \"100%25\"",
        "100%",
        "::endgroup::",
        "::group::workflow test step 2/2: \"false\"",
        "::endgroup::",
        "::error title=packager::workflow test step 2/2 failed with status 1: \"false\"",
      ])
    end
  end

  it "groups workflow steps in GitLab CI" do
    with_project do |root|
      create_workflow_project(root, "test: {steps: [{run: [printf, partial]}, {run: [\"false\"]}]}")
      status, output, errors = run_cli(["run", "test", root], {"GITLAB_CI" => "true"})
      status.should eq(1)
      sections = output.scan(/^\e\[0Ksection_start:\d+:(\w+)\r\e\[0K([^\n]+)\n((?:partial\n)?)\e\[0Ksection_end:\d+:(\w+)\r\e\[0K\n/m)
      sections.map(&.[2]).should eq(["workflow test step 1/2: \"printf\" \"partial\"", "workflow test step 2/2: \"false\""])
      sections.map(&.[3]).should eq(["partial\n", ""])
      sections.map(&.[1]).should eq(sections.map(&.[4]))
      sections.map(&.[1]).uniq.size.should eq(2)
      output.should_not contain("::")
      errors.should contain("packager: workflow test step 2/2 failed with status 1")
    end
  end

  it "keeps empty workflows out of written manifests" do
    Packager::Manifest.new("demo", "1.2.0").to_json.should_not contain("workflows")
    Packager::ManifestSchema.document["properties"]["workflows"]["additionalProperties"]["required"].should eq(["steps"])
  end
end
