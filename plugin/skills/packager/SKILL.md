---
name: packager
description: Build, verify, install, and release reproducible Linux project packages with Packager.
---

# Packager

Use Packager to turn a project directory into deterministic `tar.gz` and `zip` archives or a self-contained Linux `.run` installer. Manifests are language-neutral. Compilation, code generation, tests, and signing belong in packaging actions.

## Workflow

1. Run `packager init [PROJECT]` to create a manifest. Interactive gum prompts are the default in a real terminal; use `--no-interactive` for defaults or automation. An existing `README.md` and `LICENSE` are mapped to `share/doc/NAME/` unless the package already has them there; add mappings for documents created later, and remove the mapping of a document that a packaging action creates there.
2. Edit `packager.json` or `packager.yml` to select files, formats, dependencies, installer settings, and actions.
3. Optionally run `packager schema --output packager.schema.json` and reference it with `$schema` in the manifest.
4. Run `packager check [PROJECT]` to validate the manifest, then `packager build [PROJECT]`, from any directory.
5. Run `packager inspect ARTIFACT [--json]` and `packager verify ARTIFACT... [--require-checksum]` before publishing. In CI jobs, run `packager ci [PROJECT]` instead of separate build and verify steps.
6. Install the `.run` artifact with an explicit user-local prefix when system installation is not intended.

## Manifest selection

Packager auto-discovers `packager.json` or `packager.yml`. When both exist, choose one with `--config`; `.yaml` is also accepted for explicit paths. JSON is the initialization default. Existing YAML manifests are rewritten as YAML.

Minimal YAML example:

```yaml
$schema: ./packager.schema.json
name: my-app
version: 1.0.0
formats: [tar.gz, zip, run]
files:
  - bin/my-app
  - share/**
entrypoint: bin/my-app
installer:
  prefix: /usr/local
actions:
  pre-packaging:
    - [make, build]
```

Important behavior:

- Package paths preserve project-relative source paths. Stage files under the exact layout wanted in the archive; Packager does not strip staging-directory prefixes.
- Source directories are recursive. Empty directories are preserved.
- `excludes` removes complete directory subtrees, including directly selected descendants.
- The output directory is excluded automatically and cannot be the project root.
- `entrypoint` is optional but must identify a selected executable.
- Sources must stay inside the canonical project root. Symbolic links, including symlinked ancestors, are rejected.
- The installer records its files in `share/packager/NAME.receipt` below the prefix and replaces unchanged recorded files on upgrades. It stops when other or edited files exist at its paths, unless they are identical to the packaged ones; `--force` replaces them. Check the listed files before using it. Installations by Packager 0.12.0 and older have no receipt, so their first upgrade needs `--force`. Upgrades remove unchanged recorded files that the new version dropped; `--uninstall` removes all unchanged recorded files. Changed files stay and are listed. For a shared prefix such as `/usr/local` or `~/.local`, do not select `README.md` or `LICENSE` in `files`; map them to `share/doc/NAME/` with `dependencies.files` and `bundle: true`.
- Dependency mappings are optional and explicit. Do not bundle source libraries already compiled into a binary.

## Packaging actions

Use argument arrays, not shell command strings:

```yaml
actions:
  pre-packaging:
    - [shards, build, --release]
    - [scripts/pre-packaging]
  post-packaging:
    - [scripts/sign-artifacts, dist]
```

Pre-actions run after output-directory creation and before source collection, so generated binaries can be packaged. Post-actions run after every artifact and SHA-256 sidecar exists. Commands run directly from the project root without implicit shell interpretation. Use `["sh", "-c", "..."]` only when shell syntax is necessary.

The first failed action stops the build. Pre failure prevents new artifacts; post failure leaves completed artifacts intact. Standard input is closed, while output and error are forwarded. Artifacts and sidecars are published only after all selected formats build successfully; publication precedes post-actions.

Action environment:

- `PACKAGER_PHASE`: `pre-packaging` or `post-packaging`
- `PACKAGER_PROJECT`: absolute project root
- `PACKAGER_OUTPUT`: absolute output directory
- `PACKAGER_NAME` and `PACKAGER_VERSION`: manifest metadata
- `PACKAGER_FORMATS`: comma-separated selected formats
- `PACKAGER_PLATFORMS`: comma-separated selected platforms; `PACKAGER_PLATFORM`: the one being built, empty without one and during post-packaging
- `PACKAGER_ARTIFACTS`: newline-separated absolute artifact paths; empty during pre-packaging

`platforms: [x86_64, aarch64]` (also `riscv64`) builds separate packages named `NAME-VERSION-PLATFORM.FORMAT`. Pre-actions, collection, and packaging repeat for each platform; post-actions run once. Packager does not cross-compile: pre-actions must build for `$PACKAGER_PLATFORM` and replace the previous platform's files. An ELF `entrypoint` for another machine fails the build. The `.run` installer refuses other machines. Packager 0.7.1 and older reject `platforms`.

Set `"repository"` (public repository, `run` format required) to `OWNER/NAME` for GitHub, `https://gitlab.com/GROUP/NAME`, or `https://tangled.org/HANDLE/NAME` to also write `install.sh` to the output directory. Upload it to the release with the `.run` files, under the tag `vVERSION` or `VERSION`; users then run the command that the build prints, on GitHub `curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh`, and again to upgrade. Upload with `glab release create TAG FILES...` on GitLab and `tangled artifact upload --tag TAG FILES...` on Tangled. It installs to `~/.local`, checks the pinned SHA-256, and stops when shared libraries are missing. Builds that leave out `run` or a declared platform write no script; for platforms built on separate machines, collect the packages in one directory and run `packager merge dist/*.run`, which writes `install.sh` and `SHA256SUMS` without rebuilding. Packager 0.8.0 and older reject `repository`; 0.9.1 and older accept only `OWNER/NAME`.

`package: { release: true, secrets: [SIGNING_KEY] }` names the environment variables that actions and `packager package` need, and whether `packager package` publishes by default. Missing secrets stop a build with actions before the first one; values are masked in output. Packager 0.15.1 and older reject `package`.

Actions execute arbitrary programs with the current user's permissions. Review manifests before building untrusted projects. Prefer detached signatures over modifying artifacts after checksum generation.

## Workspaces

`workspace: { members: [packages/*, tools/cli] }` in the manifest at the top of a repository lists the packages of a monorepo. Each has its own manifest, and `needs: [core]` there names members it needs. `packager workspace [--json]` lists them in build order. `packager workspace --since origin/main` lists only those that changed since the branch left that commit, and those that need them; a change outside of all members affects every member. `build` and `run` take one package directory at a time. Packager 0.17.0 and older reject `workspace`, `needs`, and `paths` in `pushes`.

## Named workflows

Define reusable command sequences for local use and CI:

```yaml
workflows:
  test:
    description: Run the test suite
    steps:
      - run: [make, test]
  release:
    needs: [test]
    env: { MODE: release }
    steps:
      - name: Package
        run: [packager, ci, --reproducible]
```

- Workflow fields: `description`, `needs`, `env`, `secrets`, `inputs`, `matrix`, `cache`, and required `steps`. Step fields: required `run`, plus `name`, `env`, `directory` relative to the project root, `timeout` in seconds, `when` (`success`, `failure`, `always`), and `continue-on-error`.
- `packager run NAME` runs `needs` first, each workflow once. After a failed step only steps with `when: failure` or `when: always` run, workflows that need the failed one are skipped, and the exit status is 1. `--dry-run` prints the steps, `--list` prints the workflows.
- `--clean` runs in a temporary checkout of the last commit, `--revision REV` in one of another commit. Everything written there, including `dist/`, is removed afterwards, except cached directories. `--config` must name a file inside the repository.
- `cache: { directories: [lib], key: [shard.lock] }` keeps directories between `--clean` and `--revision` runs while the contents of the key files stay the same. Both lists are required and hold literal relative paths. Entries never change for the same key. Nothing is stored after a failed step, even with `continue-on-error`, and the cache is not used when one of the directories exists before the first step. Compiler upgrades do not change the key. Do not cache committed directories or secrets.
- `matrix` maps keys to lists of strings (`python: ["3.9", "3.13"]`) and runs the workflow once per combination. `{matrix.KEY}` is replaced in `run`, `name`, `directory`, `env` values, and `cache` paths.
- `inputs: { tag: { description: Release to import, default: v1 } }` declares values for `packager run NAME --input tag=v2`; without `default` the input is required. `{input.NAME}` is replaced in the same places as `{matrix.KEY}`. Values are not masked; use `secrets` for confidential ones.
- `--jobs N` runs up to N workflows and matrix combinations at once; the default is 1. They share the project directory and must not write the same paths.
- `--container IMAGE` runs every step in a new rootless Podman container that sees only the checkout. It requires `--clean` or `--revision`; push hooks and runners always have a commit. The image must contain the tools, git commands on the project do not work in steps, and only workflow variables and declared secrets are passed.
- `run` is an argument array without implicit shell. `packager` as executable means the running binary; pass `--config` in that step when the manifest is not the default one.
- `env` values must be strings (`PORT: "8080"`). Step values override workflow values. Names starting with `PACKAGER_` are reserved.
- Steps receive `PACKAGER_PROJECT`, `PACKAGER_NAME`, `PACKAGER_VERSION`, `PACKAGER_WORKFLOW`, and `PACKAGER_ENV`.
- A step appends `NAME=value` or `NAME<<END` … `END` lines to the file `$PACKAGER_ENV` to set variables for the later steps of the same workflow.
- `secrets` lists names of environment variables that must be set or stored. Their values are masked in output. Never write a secret value into the manifest.
- `packager secret set NAME [PROJECT]` stores a value for one project, for local runs, push hooks, timers and runners; the environment wins over it. It reads one line from a prompt, or everything from standard input (`packager secret set SIGNING_KEY < key.pem`). Never ask the user for a value or pass one on: tell them to run the command in their own terminal. `packager secret list [PROJECT] [--json]` shows names only, `packager secret unset NAME [PROJECT]` removes one. `packager secret exec NAME... [--project PATH] -- COMMAND...` (0.17.0 or newer) runs a command with the named secrets and masks its output; use it only for commands the user asked to run with them, never to show or store a value. The file `~/.config/packager/secrets.json` is not encrypted; do not read it.
- `--status` sets the commit status `packager/WORKFLOW` through `gh` on GitHub or `glab` on gitlab.com; Tangled is not supported. It needs `--clean` or `--revision` and a commit that is already on the server. Statuses are visible to others, so use it only when the user asks.
- `packager hook install NAME` writes a `pre-push` hook that tests the newest commit of each pushed branch or tag in a clean checkout and stops the push on failure. With `--status` it reports passed commits after the push. It changes the user's repository, so install it only when the user asks. `packager hook uninstall` removes it, `packager hook show` tells what is installed. A hook that was changed after its installation is neither replaced nor removed.
- `pushes: [{ refs: [refs/tags/v*], workflows: [publish], phase: after }]` at the manifest root maps pushed refs to workflows for `packager hook install --rules`. `phase` is `before` (default, failure stops the push) or `after` (in the background once the push has arrived, log in `packager-push.log` in the Git directory). `*` does not match a slash, `**` does. `paths: [packages/core/**]` runs a rule only when the push changes a matching file, relative to the top of the repository; new branches and tags always match. Steps read the ref from `PACKAGER_REF`. A pushed commit without the manifest runs nothing. Installing it changes the repository, so do it only when the user asks.
- `~/.config/packager/config.yml` holds the user's defaults: `run` (`jobs`, `container`, `status`), `runner.interval`, `init.formats`, `package.command`, and `pre_commit`, a list of argument arrays. Options win over it; `--no-container`, `--no-status`, and `--no-user-config` turn it off. `packager config` shows the values in effect (`--json` for scripts), `packager config --schema` the format. Change it only when the user asks.
- `packager hook install --pre-commit` runs the `pre_commit` commands before each commit; install it only when the user asks. If another program owns the hook, add `packager hook pre-commit || exit $?` near the top of that hook, before any `exec` or `exit`.
- `packager timer install NAME --schedule WHEN` runs the workflow on a systemd calendar schedule (`daily`, `'Mon..Fri 09:00'`) with a user timer. It accepts `--config`, `--clean`, `--revision`, `--jobs`, `--container`, and `--status`. `packager timer list` shows all timers with their next and last run, `packager timer uninstall NAME [PROJECT]` removes one. Steps get the `PATH` from the installation but no other shell variables.
- `packager runner install NAME --branch BRANCH` installs a systemd user service that tests every new commit on that branch of the remote, wherever it was pushed from. It changes the user's machine and runs code from the remote with their permissions unless `--container` isolates it, so install it only when they ask. `packager runner list` shows the last results.
- `packager package [--level LEVEL] [--release | --no-release] [--local]` starts the user's `package.command`, which may tag, push and publish. Run it only when the user asks for a release; `--dry-run` shows the command and missing secrets. Workflows cannot start it; use `packager ci` there.
- `build` and `ci` never start workflows. Packager 0.5.0 and older reject manifests with `workflows`, 0.12.0 and older those with `pushes` or `inputs`; later versions reject workflow fields they do not know.

Workflow steps have the same trust boundary as actions.

## Build and verification commands

```sh
packager build
packager build --format tar.gz --format run --output dist
packager build -f tar.gz,zip --config packager.yml
packager build --platform aarch64
packager build --json
packager ci --reproducible
packager ci --tag v1.0.0
packager run --list
packager run release
packager run test --clean
packager run test --clean --status
packager run test --clean --container IMAGE
packager hook install test
packager hook install --rules
packager run vendor --input tag=v1.2.0
packager merge dist/*.run
packager hook uninstall
packager hook install --pre-commit
packager config
packager secret list
packager package --dry-run
packager hook show --json
packager hook show --pre-commit --json
packager timer install test --schedule daily
packager timer list
packager timer uninstall test
packager runner install test --branch main
packager runner list
packager runner uninstall test
packager run test --jobs 4
packager inspect dist/my-app-1.0.0.tar.gz --json
packager verify dist/my-app-1.0.0.run --require-checksum
```

Builds write SHA-256 sidecars. Verification checks archive integrity and the sidecar when present; `--require-checksum` rejects a missing sidecar. Builds normalize ordering, ownership, modes, and timestamps; archive-tool environments are sanitized and ZIP timestamps use UTC. Keep archive-tool versions consistent when comparing digests.

`check --json`, `run --list --json`, `timer list --json`, and `runner list --json` write JSON to stdout; the lists are arrays, `[]` when empty.

`build --json` writes the artifact list, and `install_script` and `install_command` if `install.sh` was written, to stdout and all logs to stderr.

`packager ci` accepts every build option. It validates the manifest and tag, runs pre-packaging actions, builds, verifies every artifact with its sidecar, and runs post-packaging actions only after all checks pass. `--tag` requires the manifest version, with or without a leading `v`; pass `$GITHUB_REF_NAME`, `$CI_COMMIT_TAG` (GitLab) or `$TANGLED_REF_NAME` (Tangled) only in tag jobs. `--reproducible` runs pre-packaging actions and packaging a second time in the same tree and compares digests, so an incremental build command that skips finished work leaves compilation unchecked. In GitHub Actions it also writes error annotations, a job summary, and the step outputs `name`, `version`, `artifacts`, and, if written, `install_script`. In GitLab CI it only groups steps in log sections.

## Installation

Install a packaged application without global changes:

```sh
./dist/my-app-1.0.0.run --prefix "$HOME/.local"
```

The installer supports `--list`, `--verify`, `--prefix`, `--force`, and `--uninstall`. It validates the embedded archive before installation, rejects absolute archive paths, traversal, and existing symbolic links in destination paths, stops before any change when a directory is not writable, installs stable modes regardless of the caller's umask, and leaves the mode and owner of existing directories unchanged. Do not install into trees writable by untrusted users.

Install Packager itself from a published release:

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh
```

Or install from source:

```sh
make install
make uninstall
```

Both use `$HOME/.local/bin` by default. `PREFIX`, `BINDIR`, and `DESTDIR` can override source-install paths.

## Packager self-release

```sh
make test
make build
bin/packager build
```

This runs the specs, compiles an optimized binary, and creates `Packager-VERSION.run`, `.tar.gz`, and `.zip` in `dist/`, each with a `.sha256` sidecar. Upload all six files to the GitHub release with the tag `vVERSION` and keep their names: the curl installer builds its URLs from the tag. `install.sh` itself is served from the `main` branch.

Release binaries are dynamically linked. Build on the oldest supported Linux baseline and check runtime libraries with `ldd` when targeting other machines.
