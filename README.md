# Packager

Packager builds language-neutral Linux project packages from a JSON manifest. It produces deterministic `tar.gz` and `zip` archives plus self-contained `.run` installers. Dependency bundling is explicit and optional.

## Requirements

- Crystal 1.16 or newer to compile Packager
- GNU `tar` and `gzip` for tar archives and installers
- Info-ZIP `zip` and `unzip` for ZIP creation and inspection
- POSIX shell, `tail`, `tar`, and `mktemp` on installer targets
- Optional: `gum` 2.x for interactive project initialization

The `shpeckman/json-schema` shard generates and validates the manifest schema. Install dependencies with `shards install`.

## Build

```sh
shards install
shards build --release
# or
make build
```

## Install and uninstall

### Curl installer

Install the latest published release to `$HOME/.local/bin` without elevated privileges:

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh
```

The installer downloads the release's `.tar.gz` package, verifies its SHA-256 checksum, checks for missing shared libraries, and installs only `packager` under the user-local binary directory. Packages are published for Linux `x86_64` only; on other architectures, install from source. Set `PACKAGER_PREFIX` or `PACKAGER_BINDIR` for another location, `PACKAGER_TAG` for a specific release tag (v0.5.0 or later), or `PACKAGER_REPOSITORY` for a fork:

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | PACKAGER_PREFIX="$HOME/.packager-local" sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | PACKAGER_TAG=v0.7.1 sh
```

When Claude Code or pi is installed, the installer asks for each whether to add the [agent plugin](#agent-plugin). It does not ask without a terminal, under `sudo`, or when the plugin is already there or needs a newer release. Set `PACKAGER_PLUGINS` to `yes` to add it without a question, or to `no` to skip it.

Release binaries are dynamically linked. Required shared libraries include glibc, OpenSSL `libcrypto`, PCRE2, Boehm GC, `libgcc_s`, and zlib. Build releases on the oldest supported Linux baseline to avoid introducing newer glibc requirements.

### Source installation

Install to `$HOME/.local/bin` without elevated privileges:

```sh
make install
```

Uninstall from the same user-local directory:

```sh
make uninstall
```

Set `PREFIX` to use a different user-local directory, using the same override for installation and removal:

```sh
make install PREFIX="$HOME/.packager-local"
make uninstall PREFIX="$HOME/.packager-local"
```

`BINDIR` overrides the complete binary directory. `DESTDIR` supports staged package installations without changing the configured runtime prefix:

```sh
make install DESTDIR=/tmp/packager-package PREFIX=/usr
# installs /tmp/packager-package/usr/bin/packager
```

Run `make test` for the spec suite and `make clean` to remove build and release artifacts.

## Release

Packager packages itself with its own `packager.json`:

```sh
make test
make build
bin/packager build
```

Do not skip `make build`: a running `bin/packager` from an older version would write its own, older `.run` installer.

`dist/` then contains `Packager-VERSION.run`, `Packager-VERSION.tar.gz`, and `Packager-VERSION.zip`, each with a `.sha256` sidecar. Upload all six files to the GitHub release with the tag `vVERSION`.

Keep these names: the curl installer builds its URLs from the tag. It is served from the `main` branch, so changes to `install.sh` take effect when they are merged and must keep working with the latest published release.

## Quick start

```sh
bin/packager init /path/to/project --name my-app
cd /path/to/project
/path/to/Packager/bin/packager build
```

Initialization uses gum automatically when running in a real terminal. Use `--no-interactive` to write the default manifest in a terminal; non-TTY execution remains non-interactive automatically. `--interactive` explicitly forces interactive behavior and therefore requires a terminal.

```sh
bin/packager init /path/to/project --no-interactive
```

Interactive prompts cover metadata, artifact formats, entrypoint, dependency mappings, installer prefix, and packaging actions. `--name` and `--version` supply editable defaults. Existing manifests require confirmation before replacement unless `--force` is present. All other commands remain non-interactive and do not require gum.

The new manifest selects `bin/`, `lib/`, `share/`, and `assets/`. If the project has a `README.md` or `LICENSE`, it is mapped to `share/doc/NAME/` through `dependencies.files`, so that installing into a shared prefix does not replace the documents of other programs. A document that the package already has there is not mapped again, and one that cannot be placed there because a file is in the way is selected at the package root.

Documents that you add later need a mapping of their own. If a packaging action creates a document in `share/doc/NAME/`, remove its mapping, because two sources for one package path fail the build.

Artifacts and SHA-256 sidecars are written to `dist/`:

```text
my-app-0.1.0.tar.gz
my-app-0.1.0.tar.gz.sha256
my-app-0.1.0.zip
my-app-0.1.0.zip.sha256
my-app-0.1.0.run
my-app-0.1.0.run.sha256
```

## Manifest

Packager accepts `packager.json` and `packager.yml`; explicit `--config` paths also accept `.yaml`. Auto-discovery requires exactly one default manifest. When both JSON and YAML exist, select one with `packager build --config packager.yml`. `packager init` creates JSON by default, while replacing an existing YAML manifest preserves YAML output.

A YAML manifest uses the same fields, schema validation, and semantic checks:

```yaml
$schema: ./packager.schema.json
name: my-app
version: 1.2.0
formats: [tar.gz, zip, run]
files:
  - bin/**
  - share/**
entrypoint: bin/my-app
actions:
  pre-packaging:
    - [shards, build, --release]
```

`packager init` creates a starting manifest. A complete JSON example:

```json
{
  "$schema": "./packager.schema.json",
  "name": "my-app",
  "version": "1.2.0",
  "description": "Example application",
  "license": "MIT",
  "repository": "OWNER/NAME",
  "formats": ["tar.gz", "zip", "run"],
  "files": [
    "bin/**",
    "lib/**",
    "share/**",
    "assets/**",
    "README.md",
    "LICENSE"
  ],
  "excludes": [
    ".git",
    ".git/**",
    "dist",
    "dist/**",
    "**/*.tmp"
  ],
  "entrypoint": "bin/my-app",
  "dependencies": {
    "bundle": true,
    "files": [
      {
        "source": "vendor/example",
        "destination": "lib/example"
      },
      {
        "source": "third_party/licenses.txt",
        "destination": "share/doc/my-app/third-party-licenses.txt"
      }
    ]
  },
  "installer": {
    "prefix": "/opt/my-app"
  },
  "actions": {
    "pre-packaging": [
      ["shards", "build", "--release"]
    ],
    "post-packaging": [
      ["scripts/sign-artifacts", "dist"]
    ]
  }
}
```

### JSON Schema

Export the draft 2020-12 schema for editor completion and validation:

```sh
packager schema > packager.schema.json
# or
packager schema --output packager.schema.json
```

The schema is generated from `Packager::Manifest`, with explicit constraints for defaulted fields, artifact formats, source arrays, action commands, workflows, and closed nested objects. YAML is converted to JSON-compatible data, then receives the same validation. Builds report up to 20 violations with JSON Pointer locations. Semantic checks that require filesystem or path context remain in Packager.

### File selection

- `files` contains project-relative glob patterns. Matching directories, including empty directories, are copied recursively while preserving paths relative to the project root.
- `excludes` contains project-relative glob patterns. Excluding a directory skips its complete subtree, including when a nested file matches a `files` pattern directly.
- The selected output directory is automatically excluded, even when it is not named `dist`. It must not be the project root.
- `entrypoint` is optional. When present, it must name a selected executable file.
- Symbolic links and special files are rejected. Every source path component is checked, including symlinked ancestors, and canonical paths must remain inside the project root.
- Every selected source and dependency must remain inside the project root. Sources are revalidated immediately before staging.

### Dependencies

Language-neutral packaging cannot safely infer dependencies. Set `dependencies.bundle` to `true` and map each project-local file or directory explicitly. A source file maps to its exact destination; a source directory maps recursively below its destination. When `bundle` is `false`, mappings are ignored.

### Packaging actions

`actions.pre-packaging` and `actions.post-packaging` contain ordered argument-array commands. Each command runs once per `packager build` or `packager ci`, except that `packager ci --reproducible` runs pre-packaging actions twice and [platforms](#platforms) repeat them. Commands run directly from the project root without implicit shell interpretation. Use an explicit shell command such as `["sh", "-c", "..."]` only when shell syntax is required. Interactive initialization collects executables and arguments separately, preserving spaces without quoting rules.

- Pre-packaging actions run after creating the output directory but before source collection. Generated binaries and other selected files therefore enter the package.
- Post-packaging actions run after every selected format and SHA-256 sidecar has been written. Prefer detached signatures over modifying artifacts, which would invalidate their sidecars.
- Standard input is closed. Standard output and error are forwarded, and every command is logged before execution.
- The first nonzero exit stops the build. A pre-packaging failure prevents new artifact creation; a post-packaging failure leaves completed artifacts and checksums in place.

Actions inherit the current environment plus these overrides:

| Variable             | Value                                                                 |
|----------------------|-----------------------------------------------------------------------|
| `PACKAGER_PHASE`     | `pre-packaging` or `post-packaging`                                   |
| `PACKAGER_PROJECT`   | Absolute project root                                                 |
| `PACKAGER_OUTPUT`    | Absolute artifact output directory                                    |
| `PACKAGER_NAME`      | Manifest package name                                                 |
| `PACKAGER_VERSION`   | Manifest package version                                              |
| `PACKAGER_FORMATS`   | Comma-separated selected formats, including CLI overrides             |
| `PACKAGER_PLATFORMS` | Comma-separated selected platforms; empty when none are declared      |
| `PACKAGER_PLATFORM`  | Platform being built; empty without one and during post-packaging     |
| `PACKAGER_ARTIFACTS` | Newline-separated absolute artifact paths; empty during pre-packaging |

**Trust boundary:** actions and workflow steps execute arbitrary programs with the current user's permissions. Review manifests before building untrusted projects or running their workflows.

### Platforms

`platforms` lists the machine architectures that get their own packages: `x86_64`, `aarch64`, and `riscv64`, named as `uname -m` prints them.

```yaml
platforms: [x86_64, aarch64]
actions:
  pre-packaging:
    - [sh, -c, './build.sh --target "$PACKAGER_PLATFORM"']
```

- Packages are named `NAME-VERSION-PLATFORM.FORMAT`. Without `platforms`, they are named `NAME-VERSION.FORMAT`.
- For each platform in turn, Packager runs the pre-packaging actions, collects the files, and builds every format. Post-packaging actions run once, after all platforms. Nothing is published unless every platform succeeds; until then, finished packages wait in a private directory below `$TMPDIR` or `/tmp`.
- Packager does not cross-compile. The actions must build for `$PACKAGER_PLATFORM` and replace the files of the previous platform, because all platforms share the project directory. The build fails when `entrypoint` is an ELF program for another machine; other files are not checked.
- `--platform` builds only some of the declared platforms.
- The `.run` installer of a platform refuses to install on other machines, even with `--force`. `--list` and `--verify` work everywhere.
- Packager 0.7.1 and older reject manifests with `platforms`.

### Install command for your project

Set `repository` to the repository that holds your releases:

```json
"repository": "OWNER/NAME"
```

| Releases on | `repository`                                        |
|-------------|-----------------------------------------------------|
| GitHub      | `OWNER/NAME` or `https://github.com/OWNER/NAME`     |
| GitLab      | `https://gitlab.com/GROUP/NAME`, subgroups included |
| Tangled     | `https://tangled.org/HANDLE/NAME`                   |

Self-managed GitLab servers are not supported.

`packager build` then also writes `install.sh` to the output directory and prints the command that runs it, here for GitHub:

```sh
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh
```

Upload `install.sh` to the release together with the `.run` files. The release tag must be the version, with or without a leading `v`. Packager does not upload anything itself:

- On GitLab, `glab release create TAG FILES...` uploads the files and links them under their names. A release link made by hand needs a `direct_asset_path` of `/FILENAME`, or the download fails with a 404.
- On Tangled, push the tag, then run `tangled artifact upload --tag TAG FILES...`. The install command uses the newest tag, so it fails until that tag has its files. Tangled warns that uploaded files may be garbage collected after some time.

The script downloads the `.run` package of the machine, checks it against the SHA-256 recorded at build time, and installs it to `~/.local`. If the entrypoint lacks shared libraries, it lists them and installs nothing. Options after `sh -s --` go to the `.run` installer:

```sh
# Upgrade, replacing existing files
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh -s -- --force
# Install somewhere else
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh -s -- --prefix /opt/demo
```

- The repository must be public; downloads from a private one fail with a 404.
- `formats` must include `run`.
- A build that leaves out `run` or a declared platform writes no `install.sh`, because the script would miss packages.
- Packager does not replace an `install.sh` it did not generate; the build fails instead.
- `install.sh` has no checksum sidecar and is not in the artifact list.
- Packager 0.8.0 and older reject manifests with `repository`. Packager 0.9.1 and older accept only `OWNER/NAME`.

### Workflows

Workflows are named command sequences that run the same way on a workstation and in any CI system:

```yaml
workflows:
  test:
    description: Run the test suite
    steps:
      - run: [make, test]
  release:
    needs: [test]
    env:
      MODE: release
    steps:
      - name: Build
        run: [make, all]
        directory: native
      - name: Package
        run: [packager, ci, --reproducible]
```

```sh
packager run --list
packager run release --dry-run
packager run release
packager run release --clean
```

- `needs` names workflows to run first. Each workflow runs once, in the listed order.
- `run` is an argument array without implicit shell interpretation. Use `["sh", "-c", "..."]` when shell syntax is necessary.
- The executable name `packager` means the running Packager binary. Such a step does not inherit `--config`; pass it in the step when needed.
- `directory` is relative to the project root, which is the default.
- `env` can be set on a workflow and on a step; the step wins. Values must be strings, so quote numbers and booleans: `PORT: "8080"`. Names starting with `PACKAGER_` are reserved.
- A needed workflow uses its own `env`, not the one of the workflow that needs it.

Every step receives `PACKAGER_PROJECT`, `PACKAGER_NAME`, `PACKAGER_VERSION`, `PACKAGER_WORKFLOW`, and `PACKAGER_ENV`. Standard input is closed.

Unknown `needs`, dependency cycles, and invalid steps are manifest errors, so nothing runs and `packager check` reports them. `packager build` and `packager ci` never start workflows.

Packager 0.5.0 and older reject manifests that contain `workflows`. Later versions reject the workflow fields they do not know yet, so update Packager wherever the manifest is used before adding new ones.

#### Failures and timeouts

```yaml
workflows:
  test:
    steps:
      - run: [make, test]
        timeout: 600
      - run: [make, lint]
        continue-on-error: true
      - run: [sh, -c, "cat logs/*.log"]
        when: failure
      - run: [docker, compose, down]
        when: always
```

- After a failed step, the workflow runs only its remaining steps with `when: failure` or `when: always`. The default is `when: success`.
- `continue-on-error: true` reports a failed step and carries on as if it had succeeded.
- `timeout` is a limit in seconds. The step and the processes it started are stopped, and the step counts as failed. It needs `setsid` from util-linux, and such a step has no controlling terminal, so it cannot ask for a password.
- A missing `directory` or program is a failed step too.
- Workflows that need a failed one are skipped. Other workflows still run.
- The run ends with exit status 1 and the first failure. An interrupted run stops the current step with its running child processes and exits with 128 plus the signal number. Without a `timeout`, a daemon that has detached from the step keeps running.

#### Clean checkouts

`--clean` runs the workflow in a temporary checkout of the last commit, so uncommitted, untracked, and ignored files cannot hide a problem. `--revision REV` does the same for another commit. The manifest comes from that commit too.

The checkout is removed afterwards **with everything written to it**, including `dist/`. Only [cached directories](#caching) are kept for later runs. Write results that must survive to an absolute path outside the project. Submodules are not checked out. `--config` must name a file inside the repository.

#### Caching

A clean checkout starts without installed dependencies. `cache` keeps directories between clean runs:

```yaml
workflows:
  test:
    cache:
      directories: [lib]
      key: [shard.lock]
    steps:
      - run: [shards, install]
      - run: [crystal, spec]
```

`directories` are stored after the workflow passes and restored before its first step as long as the contents of the `key` files stay the same. Both lists name paths relative to the project root, without wildcards.

- Only runs with `--clean` or `--revision` use the cache, and push hooks, timers and runners that run this way. Other runs neither read nor write it.
- Each manifest, workflow, matrix combination, and container image has its own entries. An entry never changes: with the same key files, later runs restore the same contents.
- Nothing is stored after a run in which a step failed, even one with `continue-on-error`.
- If one of the directories exists before the first step, because another workflow or matrix combination of the same run made it, the cache is neither read nor written.
- Upgrading a compiler or a system library does not change the key. Add a file that names the version to `key`, or delete the cache.
- The checkout has a different path in every run, so absolute paths inside cached files are out of date.
- A key file that does not exist, or a directory that contains committed files, fails the workflow before its first step. Problems with the cache itself are only warnings.
- Cached files are not encrypted. Do not cache secrets.

The cache is in `$XDG_CACHE_HOME/packager/workflows`, by default `~/.cache/packager/workflows`. Runs that use the cache remove entries unused for 30 days, and all but the three most recently used of each workflow and matrix combination. The directory is safe to delete while no workflow is running.

#### Matrix

A workflow with a `matrix` runs once for each combination of its values:

```yaml
workflows:
  test:
    matrix:
      python: ["3.9", "3.13"]
      mode: [debug, release]
    env:
      MODE: "{matrix.mode}"
    steps:
      - run: ["python{matrix.python}", -m, pytest]
```

- `{matrix.KEY}` is replaced in `run`, `name`, `directory`, `env` values, and `cache` paths. A key that the matrix does not declare is a manifest error. Other braces stay as they are.
- Values must be strings on one line, so quote numbers: YAML reads `3.10` as `3.1`. A matrix has at most 256 combinations.
- A failed combination does not stop the others, but workflows that need this one are skipped.

#### Parallel jobs

`packager run NAME --jobs N` runs up to `N` workflows and matrix combinations at the same time, as soon as those they need have succeeded. The default is 1, in the listed order. The output of each one is printed as a whole when it ends.

Parallel jobs share the project directory, so they must not write the same paths.

#### Passing variables between steps

A step sets variables for the later steps of its workflow by appending to the file named by `PACKAGER_ENV`:

```yaml
workflows:
  release:
    steps:
      - run: [sh, -c, 'echo "COMMIT=$(git rev-parse HEAD)" >> "$PACKAGER_ENV"']
      - run: [sh, -c, 'echo "Building $COMMIT"']
```

A value with several lines is written between two delimiter lines:

```sh
{ echo "NOTES<<END"; git log -5 --oneline; echo "END"; } >> "$PACKAGER_ENV"
```

- A step's own `env` wins over these variables, and they win over the workflow's `env`.
- They do not reach other workflows or other matrix combinations.
- Names starting with `PACKAGER_` are reserved. An invalid line fails the step.
- One variable can hold just under 128 KiB, and all variables of a workflow together 1 MiB.

#### Secrets

`secrets` names environment variables that a workflow needs. The manifest never contains their values:

```yaml
workflows:
  publish:
    secrets: [REGISTRY_TOKEN]
    steps:
      - run: [sh, -c, './publish.sh --token "$REGISTRY_TOKEN"']
```

- A missing or empty secret stops the run before the first step.
- Their values are replaced by `***` in step output, displayed commands, and errors. Longer lines of a multiline secret are masked individually too.
- Masking prevents accidents. It does not stop a step from printing a secret in another form, such as Base64, or from writing it to a file.
- Output passes through Packager to be masked, so programs may turn off colors and progress bars.

#### Commit status

`--status` reports the result to GitHub or GitLab as the commit status `packager/WORKFLOW`:

```sh
packager run test --clean --status
```

- It needs `--clean` or `--revision`, because a status describes a commit and not a working tree.
- The repository comes from the push URL of the project's remote. It must be on github.com, on a GitHub host that `gh` is signed in to, or on gitlab.com. The commit must already be there.
- Statuses are set through the GitHub CLI `gh` or the GitLab CLI `glab`, which must be installed and signed in with write access to the repository.
- GitLab shows the status as a job. If the commit has no pipeline, GitLab creates one for it.
- Tangled is not supported, because it documents no way to set a status from outside its own CI.
- The status contains the result and the duration, never output or error messages.
- If the status cannot be set, the run fails.

#### Containers

`--container IMAGE` runs every step in a container instead of directly on your machine. It needs [Podman](https://podman.io), run as a normal user:

```sh
packager run test --clean --container docker.io/library/debian:stable-slim
packager runner install test --container docker.io/library/debian:stable-slim
```

- `packager run` and `packager timer install` require `--clean` or `--revision` with it. Push hooks and runners always test a commit.
- Steps see the checkout and the image, not your home directory or the repository. `.git` is read-only, and git commands on the project do not work in steps.
- Every step gets a new container. Only the checkout and the variables written to `PACKAGER_ENV` carry over, so the image must contain the tools.
- Steps get the variables of the workflow and its declared secrets, and nothing else from your environment.
- Steps are root in the container, which is your user outside of it. Do not run Packager itself as root: root in the container is then root on your machine.
- Steps can use the network.
- A missing image is pulled. An existing one is never updated; run `podman pull IMAGE` for that.
- A step that starts with `packager` uses the running Packager. The image must contain the libraries it needs in a recent enough version, such as a glibc at least as new as the one Packager was built with.

#### Push hook

`packager hook install` runs a workflow before every `git push` from this repository:

```sh
packager hook install test --jobs 4 --status
```

- The newest commit of each pushed branch or tag is tested in a clean checkout, not every commit in between. A failed workflow stops the push. Deleted branches and tags are skipped.
- With `--status`, a background process waits up to about ten minutes for the commits to appear on GitHub or GitLab and then marks the tested ones as passed. Problems are logged to `packager-status.log` in the Git directory. A stopped push sends no status, because the server does not have the commit.
- The hook stores the path of the `packager` executable and the given options. Run the command again to change them. `packager hook uninstall` removes the hook.
- Both commands leave a `pre-push` hook alone that Packager did not install or that was changed since. Hook directories shared through the global or system Git configuration are refused.
- `git push --no-verify` skips the hook, so it does not replace checks that the server enforces.

#### Timers

`packager timer install` runs a workflow on a schedule, with a systemd user timer:

```sh
packager timer install test --schedule daily
packager timer install test path/to/project --schedule 'Mon..Fri 09:00' --clean --status
packager timer list
packager timer uninstall test path/to/project
```

- `--schedule` takes a systemd calendar expression. `systemd-analyze calendar 'Mon..Fri 09:00'` shows when one runs next. Runs may start up to a minute late.
- `--config`, `--clean`, `--revision`, `--jobs`, `--container`, and `--status` work as in `packager run`. Without `--clean` or `--revision` the workflow runs in the project directory as it is at that time.
- Each workflow of a project has at most one timer. Installing it again replaces the schedule and the options.
- A run that was missed while the computer was off is caught up once. A run that is due while the previous one is still going starts when that one ends.
- Steps get the `PATH` of the shell that installed the timer, but no other variables of that shell. Install the timer again after moving `packager` or changing `PATH`.
- The timer belongs to the path of the project. Before or after moving a project, run `packager timer uninstall` with the old path, then install the timer for the new one. The new unit has another name, so secrets have to be added again. `packager timer list` points out timers whose project is missing.
- Pass secrets with `systemctl --user edit UNIT.service`, where `UNIT.timer` is the unit that `packager timer list` shows. Add a `[Service]` section with `EnvironmentFile=/path/to/file`, and make that file readable only by you. `timer uninstall` keeps this addition.
- `journalctl --user -u UNIT.service` shows the output.
- User timers run only while you are logged in, unless you enable lingering with `loginctl enable-linger`.
- Unit files that were changed after their installation are neither replaced nor removed.

#### Runner

A runner tests every new commit on the branches of a remote, wherever it was pushed from. It is a systemd user service that asks the remote for new commits, so it needs neither an open port nor a webhook:

```sh
packager runner install test --branch main --status
packager runner list
packager runner uninstall test
```

- `--branch` can be given more than once. Without it, the runner watches the default branch of the remote. `--remote` names the remote, `origin` by default.
- `--interval SECONDS` sets how often the runner asks, 60 by default and at least 10. While the remote cannot be reached, it asks less often, at most five minutes apart.
- Each run uses a clean checkout of the commit, as `--revision` does. Your branches and working tree stay as they are.
- When several commits arrive between two checks, only the newest one of each branch is tested. A commit that failed is not tested again, a run that was interrupted is.
- `--status` sets the result as a commit status on GitHub or gitlab.com. `--jobs`, `--config`, and `--container` work as in `packager run`.
- Steps run with your permissions, unless [`--container`](#containers) isolates them. Watch only branches that people you trust can push to. Pull requests from forks are never tested.
- There is at most one runner per workflow and project. Installing it again replaces it. Reinstall it after moving the project.
- The service uses the `PATH` of the shell that installed it. Pass secrets with `systemctl --user edit UNIT.service` and an `EnvironmentFile=` line.
- `journalctl --user -u UNIT.service` shows the output. `packager runner list` shows the unit and the last result of each branch.
- User services stop when you log out, unless you run `loginctl enable-linger`.
- This is not a GitHub Actions runner: it runs the workflows of `packager.json`, not those in `.github/workflows`.

### Reproducibility

With identical archive-tool versions, selected contents, paths, executable bits, manifest metadata, and Packager version, builds produce byte-identical artifacts. Files are sorted, non-executable modes become `0644`, executable modes become `0755`, ownership is normalized, and timestamps are fixed at `2000-01-01 00:00:00 UTC`. Archiver option environment variables are cleared, ZIP builds use UTC, and temporary workspaces are private to the current user.

Artifacts and sidecars are staged privately and published only after every selected format builds successfully. A later format failure leaves previously published artifacts unchanged. Post-packaging actions run after publication, so their failures leave the completed artifact set in place.

## Commands

Validate the manifest without building or running actions:

```sh
packager check
packager check --json
```

Build all manifest formats:

```sh
packager build
```

Build selected formats and choose output location:

```sh
packager build --format tar.gz --format run --output build/packages
packager build -f tar.gz,zip
packager build --platform aarch64
```

Use an alternate manifest:

```sh
packager build --config packaging/release.json
packager build --config packager.yml
```

List the built artifacts as JSON:

```sh
packager build --json
```

The document holds `name`, `version`, and `artifacts` with `format`, `path`, `bytes`, `sha256`, and, if the manifest declares platforms, `platform`. If the build wrote `install.sh`, it also holds `install_script` and `install_command`. Action output and logs go to standard error.

Run a workflow from the manifest:

```sh
packager run --list
packager run test
packager run test path/to/project --config packager.yml
packager run test --clean
packager run test --revision v1.0.0
packager run test --jobs 4
packager run test --clean --status
packager run test --clean --container IMAGE
packager hook install test
packager hook uninstall
packager timer install test --schedule daily
packager timer list
packager timer uninstall test
packager runner install test --branch main
packager runner list
packager runner uninstall test
```

Add `--json` to `packager run --list`, `packager timer list`, or `packager runner list` for a machine-readable array.

Export the manifest schema:

```sh
packager schema --output packager.schema.json
```

Print the embedded agent skill document from any working directory:

```sh
packager skill
```

Inspect archive contents:

```sh
packager inspect dist/my-app-1.2.0.tar.gz
packager inspect dist/my-app-1.2.0.zip --json
packager inspect dist/my-app-1.2.0.run
```

Use `--json` for machine-readable artifact metadata and entries.

Verify archive integrity and its checksum sidecar when present:

```sh
packager verify dist/my-app-1.2.0.tar.gz
packager verify dist/my-app-1.2.0.tar.gz --require-checksum
packager verify dist/*.tar.gz dist/*.zip dist/*.run
```

`--require-checksum` makes a missing sidecar a verification failure for CI and release checks. With several artifacts, every one is checked and all failures are reported.

## Continuous integration

`packager ci` builds, checks, and only then runs post-packaging actions, so nothing is signed or uploaded from a failed check:

```sh
packager ci
packager ci --reproducible
packager ci --tag v1.2.0
```

It accepts every `packager build` option and runs these steps in order:

1. Validate the manifest. With `--tag`, fail unless the tag is the manifest version, with or without a leading `v`. No action has run yet.
2. Run pre-packaging actions and build every selected format, for each platform.
3. Verify every artifact and its checksum sidecar.
4. With `--reproducible`, run pre-packaging actions and packaging again, then compare SHA-256 digests. The second build is discarded.
5. Run post-packaging actions.

A failed check exits with status 1 and leaves the artifacts in the output directory for debugging.

The second build uses the same working tree. If a pre-packaging command skips work that is already done, as `make` does, the check covers packaging but not compilation. Use a clean build command to cover both.

### GitHub Actions

Inside a GitHub Actions job, `packager ci` also reports failures as error annotations, adds an artifact table to the job summary, and sets the step outputs `name`, `version`, and `artifacts` (one absolute path per line), plus `install_script` if the build wrote `install.sh`. With Packager installed on the runner:

```yaml
- id: package
  run: packager ci --reproducible
- uses: actions/upload-artifact@v4
  with:
    path: ${{ steps.package.outputs.artifacts }}
```

`artifacts` lists only the packages. Each checksum sidecar is next to its package, at the same path plus `.sha256`; upload those too if a later job runs `packager verify --require-checksum`.

Pass the tag only in jobs triggered by a tag. On branch pushes `GITHUB_REF_NAME` is the branch name, so the check would fail:

```yaml
- if: github.ref_type == 'tag'
  run: packager ci --tag "$GITHUB_REF_NAME"
```

`packager run` works in jobs too. It puts each step in a collapsible log group and reports a failed step as an error annotation:

```yaml
- run: packager run test
```

On GitHub Actions, GitHub provides triggers, runners, and the values of secrets. Pass those that a workflow declares in the step's `env`. To run a workflow without GitHub Actions, use the [push hook](#push-hook), a [timer](#timers) or a [runner](#runner).

### GitLab CI

Inside a GitLab CI job, `packager ci` and `packager run` put their steps in collapsible log sections. Packager sets no job outputs there; collect the packages by path. With Packager installed on the runner and `dist` as the output directory:

```yaml
package:
  script:
    - packager ci --reproducible
  artifacts:
    paths: [dist/]

package-tag:
  rules:
    - if: $CI_COMMIT_TAG
  script:
    - packager ci --tag "$CI_COMMIT_TAG"
```

### Tangled

`packager ci` and `packager run` work in Tangled pipelines with plain log output. To check a tag, add `.tangled/workflows/package.yml` with a trigger for tags only:

```yaml
when:
  - event: push
    tag: ["v*"]

engine: nixery

steps:
  - name: Package
    command: packager ci --tag "$TANGLED_REF_NAME"
```

The example assumes that Packager and your build tools are available in the pipeline. In a workflow that also runs for branches, pass `--tag` only when `TANGLED_REF_TYPE` is `tag`.

## Linux installer

The `.run` artifact embeds the complete `tar.gz` payload. It does not need Packager on the target machine.

```sh
./my-app-1.2.0.run --verify
./my-app-1.2.0.run --list
./my-app-1.2.0.run
./my-app-1.2.0.run --prefix "$HOME/.local"
./my-app-1.2.0.run --force
```

The configured prefix must be absolute. Installation copies package paths below that prefix. For example, `bin/my-app` becomes `/opt/my-app/bin/my-app` with the example configuration. Use suitable privileges for system directories.

If files already exist at the same paths, the installer lists them and stops without changing anything. `--force` replaces them; installing the same package again or upgrading it needs `--force` too. A directory in the place of a packaged file always stops the installation.

In a prefix that several programs share, such as `/usr/local` or `~/.local`, a `README.md` or `LICENSE` at the package root collides with that of another program. Map such files to `share/doc/NAME/` with `dependencies.files` instead of selecting them in `files`.

Before modifying files, the installer verifies the embedded archive and scans every destination path. It rejects the prefix or any existing destination component that is a symbolic link. Archive-listing failures abort installation before the prefix is created. A directory that the installer needs to write to but cannot also stops it before any change. Installed file modes are `0644` and `0755`, independent of the caller's umask. Existing directories keep their mode and owner. Do not install into trees writable by untrusted users; pathname checks cannot eliminate concurrent filesystem replacement races.

## Agent plugin

`plugin/` holds a plugin for Claude Code and an extension for pi. Both use the installed `packager`, which must be newer than 0.11.0. The [curl installer](#curl-installer) offers to add them; to add them yourself:

In Claude Code 2.1.275 or later:

```
/plugin install packager --marketplace shpeckman/Packager
```

In pi, from the repository or from a clone:

```sh
pi install git:github.com/shpeckman/Packager
pi install ./plugin
```

| Command                           | Effect                                                 |
|-----------------------------------|--------------------------------------------------------|
| `/packager:panel`                 | Opens or closes the panel, in pi also with `alt+k`     |
| `/packager:check`                 | Validates the manifest and lists what it defines       |
| `/packager:init [PROJECT]`        | Has the agent create a manifest that fits the project  |
| `/packager:run [NAME] [--clean]`  | Runs a workflow, or lists the workflows without a name |
| `/packager:build`, `/packager:ci` | Builds all formats, with `ci` also verifying them      |
| `/packager:stop`                  | Stops the active run and lets Packager clean up        |
| `/packager:help`                  | Lists these commands                                   |

- The panel shows the manifest, workflows, timers, runners, and the live output of the last run. It starts and stops runs, and hands a failed run to the agent.
- The agent gets the tools `check`, `workflows`, `run`, `build`, `inspect`, and `verify`, and the skill that `packager skill` prints. `run` and `build` execute commands from the manifest.
- After each edit of `packager.json` or `packager.yml` the manifest is checked, and the agent is told about an error.
- One run is active at a time in a session. The end of the session stops it. In Claude Code, `/clear` keeps it going and in the panel.
- Nothing starts by itself. The agent is told to install push hooks, timers, and runners, and to use `--status`, only when you ask for it.

## Tests

```sh
crystal spec
packager run test --clean
```

The workflow `test` in `packager.json` checks the formatting and runs `make test`, with `--clean` in a temporary checkout of the last commit.

The checks of the agent plugin need [Bun](https://bun.sh) and Claude Code:

```sh
cd plugin
bun test pi/tests
claude plugin test .
```
