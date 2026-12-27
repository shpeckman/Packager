require "./spec_helper"

# Builds `lib/made` unless it was restored, and records which of both happened.
private CACHED_WORKFLOW = <<-'YAML'
  test:
    cache: {directories: [lib], key: [lock]}
    steps:
      - run: [sh, -c, 'if test -e lib/made; then echo "hit $(cat lib/made)"; else mkdir lib && echo built > lib/made && echo miss; fi >> "$RECORD"']
  YAML

# Yields a committed project whose key file is `lock`, and a scratch directory with its cache and record.
private def with_cached_project(workflows : String = CACHED_WORKFLOW, & : String, String ->)
  with_project do |root|
    project = File.join(root, "project")
    Dir.mkdir(project)
    create_workflow_project(project, workflows)
    File.write(File.join(project, "lock"), "1\n")
    commit_all(project)
    environment = {
      "XDG_CACHE_HOME" => File.join(root, "cache"),
      "RECORD"         => File.join(root, "record"),
      "OUTSIDE"        => File.join(root, "outside"),
    }
    with_environment(environment) { yield project, root }
  end
end

private def run_clean(project : String, *options) : {Int32, String, String}
  run_cli(["run", "test", project, "--clean"] + options.to_a)
end

private def recorded(root : String) : Array(String)
  path = File.join(root, "record")
  File.exists?(path) ? File.read_lines(path) : [] of String
end

# Returns everything in the cache except its lock file.
private def stored(root : String) : Array(String)
  directory = File.join(root, "cache/packager/workflows")
  Dir.exists?(directory) ? Dir.children(directory).reject("lock").sort! : [] of String
end

private def change_key(project : String, value : String) : Nil
  File.write(File.join(project, "lock"), value)
  commit_all(project)
end

# Creates an empty cache entry that was last used *age* ago.
private def add_entry(root : String, name : String, age : Time::Span) : String
  path = File.join(root, "cache/packager/workflows", name)
  Dir.mkdir_p(path)
  time = Time.utc - age
  File.utime(time, time, path)
  name
end

# Runs the block with a program *name* in front of the PATH that runs *script*.
private def with_tool(root : String, name : String, script : String, &)
  tools = File.join(root, "tools")
  Dir.mkdir_p(tools)
  File.write(File.join(tools, name), "#!/bin/sh\n#{script}\n")
  File.chmod(File.join(tools, name), 0o755)
  with_environment({"PATH" => "#{tools}:#{ENV["PATH"]}"}) { yield }
end

describe "workflow cache" do
  it "restores directories until a key file changes" do
    with_cached_project do |project, root|
      status, output, errors = run_clean(project)
      errors.should eq("")
      status.should eq(0)
      output.should contain("workflow test cache: nothing stored for this key yet")
      output.should contain("workflow test cache: stored")

      status, output, errors = run_clean(project)
      errors.should eq("")
      status.should eq(0)
      output.should contain("workflow test cache: restored")
      output.should_not contain("cache: stored")

      change_key(project, "2\n")
      run_clean(project)[0].should eq(0)
      recorded(root).should eq(["miss", "hit built", "miss"])
      stored(root).size.should eq(2)
      Dir.exists?(File.join(project, "lib")).should be_false
    end
  end

  it "uses the key files as they were before the first step" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run: [sh, -c, 'test -e lib && echo hit >> "$RECORD"; mkdir -p lib; echo more >> lock']
      YAML
      2.times { run_clean(project)[0].should eq(0) }
      recorded(root).should eq(["hit"])
      stored(root).size.should eq(1)
    end
  end

  it "keeps modification times, permissions and symbolic links" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run:
              - sh
              - -c
              - |
                if test -e lib; then
                  stat -c '%a %Y' lib/tool >> "$RECORD"
                  readlink lib/link >> "$RECORD"
                else
                  mkdir lib
                  echo tool > lib/tool
                  chmod 750 lib/tool
                  touch -d '2001-02-03 04:05:06 UTC' lib/tool
                  ln -s tool lib/link
                fi
      YAML
      2.times { run_clean(project)[0].should eq(0) }
      recorded(root).should eq(["750 #{Time.utc(2001, 2, 3, 4, 5, 6).to_unix}", "tool"])
    end
  end

  it "does not change an entry when a run changes the restored files" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run: [sh, -c, 'mkdir -p lib; echo line >> lib/made; wc -l < lib/made >> "$RECORD"']
      YAML
      3.times { run_clean(project)[0].should eq(0) }
      recorded(root).map(&.strip).should eq(["1", "2", "2"])
    end
  end

  it "stores nothing after a failure" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run: [mkdir, lib]
          - run: ["false"]
      YAML
      run_clean(project)[0].should eq(1)
      stored(root).should be_empty
    end
  end

  it "stores nothing after an interruption" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run: [sh, -c, 'mkdir lib; echo started > "$RECORD"; exec sleep 60']
      YAML
      cancellation = Packager::Cancellation.new
      spawn do
        while recorded(root).empty?
          sleep 20.milliseconds
        end
        cancellation.cancel(Signal::TERM)
      end
      errors = IO::Memory.new
      runner = Packager::WorkflowRunner.new(
        project, Packager::Builder.new(project).manifest, IO::Memory.new, errors,
        cancellation: cancellation, cache: Packager::CacheStore.new(project, "packager.yml", errors)
      )
      expect_raises(Packager::Interrupted) { runner.run("test") }
      stored(root).should be_empty
    end
  end

  it "refuses committed directories and missing key files before the first step" do
    {
      "{directories: [assets], key: [lock]}" => "directory assets contains committed files",
      "{directories: [lib], key: [absent]}"  => "key file absent does not exist",
    }.each do |cache, message|
      with_cached_project(%(test: {cache: #{cache}, steps: [{run: [sh, -c, 'echo ran >> "$RECORD"']}]})) do |project, root|
        Dir.mkdir(File.join(project, "assets"))
        File.write(File.join(project, "assets/a.txt"), "")
        commit_all(project)
        status, _, errors = run_clean(project)
        status.should eq(1)
        errors.should contain("workflow test cache: #{message}")
        recorded(root).should be_empty
        stored(root).should be_empty
      end
    end
  end

  it "does not follow symbolic links out of the checkout" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [deps/lib], key: [lock]}
        steps:
          - run: [sh, -c, 'mkdir -p "$OUTSIDE/lib"; ln -s "$OUTSIDE" deps']
      YAML
      status, _, errors = run_clean(project)
      status.should eq(0)
      errors.should contain("leads through a symbolic link")
      stored(root).should be_empty
    end
  end

  it "keeps matrix combinations apart in parallel runs" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        matrix: {n: ["1", "2"]}
        cache: {directories: ["lib-{matrix.n}"], key: [lock]}
        steps:
          - run: [sh, -c, 'if test -e lib-{matrix.n}; then cat lib-{matrix.n}/made >> "$RECORD"; else mkdir lib-{matrix.n}; echo {matrix.n} > lib-{matrix.n}/made; fi']
      YAML
      run_clean(project, "--jobs", "2")[0].should eq(0)
      stored(root).size.should eq(2)
      status, output, _ = run_clean(project, "--jobs", "2")
      status.should eq(0)
      output.scan("cache: restored").size.should eq(2)
      recorded(root).sort.should eq(["1", "2"])
    end
  end

  it "only warns when the cache directory cannot be used" do
    with_cached_project do |project, root|
      File.write(File.join(root, "cache"), "")
      status, _, errors = run_clean(project)
      status.should eq(0)
      errors.should contain("packager: workflow test cache: ")
      recorded(root).should eq(["miss"])
    end
  end

  it "replaces a damaged entry" do
    with_cached_project do |project, root|
      run_clean(project)
      FileUtils.rm_rf(File.join(root, "cache/packager/workflows", stored(root).first, "0"))
      3.times { run_clean(project)[0].should eq(0) }
      recorded(root).should eq(["miss", "miss", "hit built", "hit built"])
      stored(root).size.should eq(1)
    end
  end

  it "leaves an incomplete entry alone while another run uses the cache" do
    with_cached_project do |project, root|
      run_clean(project)
      entry = File.join(root, "cache/packager/workflows", stored(root).first)
      FileUtils.rm_rf(File.join(entry, "0"))
      Packager::CacheStore.share(Packager::CacheStore.root) do
        status, _, errors = run_clean(project)
        status.should eq(0)
        errors.should contain("the stored directories are incomplete")
      end
      Dir.children(entry).should be_empty
      stored(root).size.should eq(1)
    end
  end

  it "keeps a complete entry that could not be copied into the checkout" do
    with_cached_project do |project, root|
      run_clean(project)
      entry = File.join(root, "cache/packager/workflows", stored(root).first)
      before = File.info(entry)
      cp = Process.find_executable("cp")
      with_tool(root, "cp", %[case "$*" in *staging-*) exec #{cp} "$@" ;; esac; echo partial > "$4/partial"; echo no space >&2; exit 1]) do
        status, output, errors = run_clean(project)
        status.should eq(0)
        output.should_not contain("cache: stored")
        errors.should contain("could not restore the directories: cp failed with status 1: no space")
      end
      File.info(entry).same_file?(before).should be_true
      run_clean(project)[0].should eq(0)
      # The step of the second run fails if the partial copy is still there.
      recorded(root).should eq(["miss", "miss", "hit built"])
    end
  end

  it "stores nothing after a tolerated failure" do
    {"exit 1", "exec sleep 20"}.each do |ending|
      with_cached_project(<<-YAML) do |project, root|
        test:
          cache: {directories: [lib], key: [lock]}
          steps:
            - run: [sh, -c, 'mkdir lib; echo half > lib/partial; #{ending}']
              timeout: 1
              continue-on-error: true
            - run: ["true"]
        YAML
        status, output, _ = run_clean(project)
        status.should eq(0)
        output.should contain("cache: not stored, because a step failed")
        stored(root).should be_empty
      end
    end
  end

  it "does not mix stored directories with those of the same run" do
    with_cached_project(<<-'YAML') do |project, root|
      deps:
        steps:
          - run: [sh, -c, 'mkdir lib; echo new > lib/made']
      test:
        needs: [deps]
        cache: {directories: [bin, lib], key: [lock]}
        steps:
          - run: [sh, -c, 'test ! -e bin; mkdir bin; cat lib/made >> "$RECORD"']
      YAML
      2.times do
        status, output, _ = run_clean(project)
        status.should eq(0)
        output.should contain("cache: not used, because lib exists already")
      end
      stored(root).should be_empty
      recorded(root).should eq(["new", "new"])
    end
  end

  it "keeps the mode and time of the directories themselves" do
    with_cached_project(<<-'YAML') do |project, root|
      test:
        cache: {directories: [lib], key: [lock]}
        steps:
          - run: [sh, -c, 'test -e lib || { mkdir -p lib/sub; chmod 500 lib/sub; touch -d @1000 lib/sub lib; chmod 750 lib; }; stat -c "%a %Y" lib lib/sub >> "$RECORD"']
      YAML
      2.times { run_clean(project)[0].should eq(0) }
      recorded(root).should eq(["750 1000", "500 1000"] * 2)
    end
  end

  it "has separate entries for everything that a run depends on" do
    base = %(cache: {directories: [lib], key: [lock]}, steps: [{run: [mkdir, lib, other]}])
    {
      "matrix"      => %(test: {matrix: {n: ["2"]}, #{base}}),
      "directories" => %(test: {matrix: {n: ["1"]}, #{base.sub("[lib]", "[other]")}}),
      "key path"    => %(test: {matrix: {n: ["1"]}, #{base.sub("[lock]", "[same]")}}),
    }.each do |change, workflows|
      with_cached_project(%(test: {matrix: {n: ["1"]}, #{base}})) do |project, root|
        File.write(File.join(project, "same"), "1\n")
        commit_all(project)
        run_clean(project)[0].should eq(0)
        create_workflow_project(project, workflows)
        commit_all(project)
        run_clean(project)[0].should eq(0)
        {change, stored(root).size}.should eq({change, 2})
      end
    end
    with_cached_project(%(test: {#{base}}\nother: {#{base}})) do |project, root|
      run_clean(project)[0].should eq(0)
      run_cli(["run", "other", project, "--clean"])[0].should eq(0)
      stored(root).size.should eq(2)
      FileUtils.cp(File.join(project, "packager.yml"), File.join(project, "second.yml"))
      commit_all(project)
      run_clean(project, "--config", "second.yml")[0].should eq(0)
      stored(root).size.should eq(3)
      with_tool(root, "uname", "echo another") { run_clean(project)[0].should eq(0) }
      stored(root).size.should eq(4)
      nested = File.join(project, "nested")
      Dir.mkdir(nested)
      {"packager.yml", "README.md", "lock"}.each do |name|
        FileUtils.cp(File.join(project, name), nested) if File.exists?(File.join(project, name))
      end
      commit_all(project)
      status, _, errors = run_clean(nested)
      errors.should eq("")
      status.should eq(0)
      stored(root).size.should eq(5)
    end
  end

  it "stops copying when the run is interrupted" do
    with_cached_project(%(test: {cache: {directories: [lib], key: [lock]}, steps: [{run: [mkdir, lib]}]})) do |project, root|
      cancellation = Packager::Cancellation.new
      spawn do
        while recorded(root).empty?
          sleep 20.milliseconds
        end
        cancellation.cancel(Signal::TERM)
      end
      errors = IO::Memory.new
      with_tool(root, "cp", %(echo started > "$RECORD"; exec sleep 30)) do
        runner = Packager::WorkflowRunner.new(
          project, Packager::Builder.new(project).manifest, IO::Memory.new, errors,
          cancellation: cancellation, cache: Packager::CacheStore.new(project, "packager.yml", errors)
        )
        elapsed = Time.measure { expect_raises(Packager::Interrupted) { runner.run("test") } }
        elapsed.should be < 10.seconds
      end
      stored(root).should be_empty
    end
  end

  it "removes unused entries after a hit and keeps the used one" do
    with_cached_project do |project, root|
      run_clean(project)
      used = stored(root).first
      add_entry(root, used, 31.days)
      add_entry(root, "#{"0" * 16}-#{"4" * 64}", 31.days)
      add_entry(root, "staging-abandoned", 1.minute)
      run_clean(project)[0].should eq(0)
      recorded(root).should eq(["miss", "hit built"])
      stored(root).should eq([used])
    end
  end

  it "removes old entries and abandoned copies" do
    with_cached_project do |project, root|
      run_clean(project)
      first = stored(root).first
      group = first.split('-').first
      recent = add_entry(root, "#{group}-#{"1" * 64}", 1.day)
      add_entry(root, "#{group}-#{"2" * 64}", 2.days)
      other = add_entry(root, "#{"0" * 16}-#{"3" * 64}", 29.days)
      add_entry(root, "#{"0" * 16}-#{"4" * 64}", 31.days)
      add_entry(root, "staging-abandoned", 1.minute)

      change_key(project, "2\n")
      run_clean(project)[0].should eq(0)
      remaining = stored(root)
      remaining.size.should eq(4)
      [first, recent, other].each { |name| remaining.should contain(name) }
    end
  end

  it "removes nothing while another run uses the cache" do
    with_cached_project do |project, root|
      run_clean(project)
      old = add_entry(root, "#{"0" * 16}-#{"4" * 64}", 31.days)
      change_key(project, "2\n")
      Packager::CacheStore.share(Packager::CacheStore.root) do
        run_clean(project)[0].should eq(0)
      end
      stored(root).should contain(old)
      stored(root).size.should eq(3)
    end
  end

  it "is used by the push hook" do
    with_cached_project do |project, root|
      commit = git(project, "rev-parse", "HEAD")
      2.times do
        input = IO::Memory.new("refs/heads/main #{commit} refs/heads/main #{"0" * 40}\n")
        args = ["hook", "pre-push", "--", "test", project, "origin", "git@github.com:acme/demo.git"]
        Packager::CLI.new(args, IO::Memory.new, IO::Memory.new, input, "/bin/false").run.should eq(0)
      end
      recorded(root).should eq(["miss", "hit built"])
    end
  end

  it "is not touched by runs in the project directory and dry runs" do
    with_cached_project do |project, root|
      run_clean(project, "--dry-run")[0].should eq(0)
      recorded(root).should be_empty
      run_cli(["run", "test", project])[0].should eq(0)
      recorded(root).should eq(["miss"])
      Dir.exists?(File.join(root, "cache")).should be_false
    end
  end

  it "rejects invalid declarations" do
    {
      "{directories: [], key: [lock]}"             => "/workflows/test/cache",
      "{directories: [lib]}"                       => "/workflows/test/cache",
      "{directories: [lib], key: [lock], keep: 1}" => "/workflows/test/cache",
      "{directories: [lib], key: [lock, lock]}"    => "/workflows/test/cache",
      "{directories: [../lib], key: [lock]}"       => %(workflow "test" cache directory),
      "{directories: [lib], key: [/etc/passwd]}"   => %(workflow "test" cache key file),
      "{directories: [a, a/b], key: [lock]}"       => %(directories must not overlap: "a" and "a/b"),
    }.each do |cache, message|
      with_project do |root|
        create_workflow_project(root, %(test: {cache: #{cache}, steps: [{run: ["true"]}]}))
        status, _, errors = run_cli(["check", root])
        status.should eq(1)
        errors.should contain(message)
      end
    end
  end
end

describe "cache entries of workflows with inputs" do
  it "keeps one entry for each set of input values" do
    workflows = CACHED_WORKFLOW.sub("  cache:", "  inputs: {mode: {default: a}}\n  cache:")
    with_cached_project(workflows) do |project, root|
      [[] of String, ["--input", "mode=b"], ["--input", "mode=a"], ["--input", "mode=b"]].each do |options|
        status, _, stderr = run_cli(["run", "test", project, "--clean"] + options)
        status.should eq(0), stderr
      end
      recorded(root).should eq(["miss", "miss", "hit built", "hit built"])
      stored(root).size.should eq(2)
    end
  end
end
