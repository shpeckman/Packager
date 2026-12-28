# User configuration

`~/.config/packager/config.yml` holds your own defaults for all projects. The file and every field in it are optional. `XDG_CONFIG_HOME` changes the directory as usual.

```yaml
run:
  jobs: 4                 # --jobs
  container: docker.io/library/debian:stable-slim   # --container
  status: true            # --status
runner:
  interval: 5m            # --interval, with the unit s, m or h
init:
  formats: [tar.gz, run]  # formats of a new manifest
pre_commit:               # commands of the pre-commit hook
  - [make, format]
  - [git, diff, --check]
package:
  command: [release-tool, --yes]   # what packager package starts
```

Options on the command line win over the file, and the file wins over the built-in defaults. `packager config` shows the path and the values in effect (`--json` for scripts), `packager config --schema` prints a JSON Schema for editors. Settings that change the contents of a package belong in the [manifest](manifest.md).

- `container` and `status` apply only to runs of a commit, such as `--clean`, push hooks, and runners. `status` is skipped when the remote is not on GitHub or GitLab. A status is visible to others.
- `--no-container` and `--no-status` turn the configured values off, `--jobs 1` runs one workflow at a time, and `--no-user-config` ignores the file for a run.
- Push hooks, timers, and runners store the values when they are installed. Install them again after a change. Timers installed by version 0.14.1 or older read the file at every run until they are installed again.

## Secrets

```sh
packager secret set REGISTRY_TOKEN
packager secret set SIGNING_KEY < key.pem
packager secret list
packager secret unset REGISTRY_TOKEN
packager secret exec REGISTRY_TOKEN -- ./publish.sh
```

`secret set` stores the value of an environment variable for one project, by default the one in the working directory. It asks for the value without showing it, or reads it from standard input. The prompt takes one line, so pass a value with several lines from a file. It never takes the value as an argument, because other programs can read those.

- [Workflows](workflows.md#secrets) and [packages](manifest.md#release-and-secrets) that declare the name get the value when they run, also from push hooks, timers, and runners.
- `secret exec` runs any command with the named secrets in its environment and replaces them with `***` in its output. The command runs in the working directory, without a shell and without input. `--project PATH` uses the secrets of another project. A missing secret stops it before it starts.
- An environment variable that is set wins over the stored value.
- Values are in `~/.config/packager/secrets.json`, which only you can read. They are **not encrypted**: every program that you run can read them. Packager refuses the file when others have access to it.
- The secrets belong to the path of the project. Store them again after moving it.
- `secret list` and `packager config` never show values.

## Release command

`packager package` starts the command in `package.command`, which does the release: Packager itself changes no version, tags nothing, and publishes nothing.

```sh
packager package --dry-run
packager package --level minor --release
packager package --local
```

- The command runs in the project, without a shell. It gets the level (`patch`, `minor`, or `major`), `--release`, and `--local` as further arguments when they apply.
- `--release` asks for a published release. Its default is `package.release` in the [manifest](manifest.md#release-and-secrets); `--no-release` turns it off. `--local` only builds.
- The secrets that `package` declares in the manifest are in its environment, and masked in its output. A missing one stops it before it starts.
- The project must be the top directory of its repository. A workflow cannot start a release, so runners, timers, and push hooks cannot either; use `packager ci` there to build packages.
- With the [project plugin](https://github.com/shpeckman/project), the command is `[python3, /path/to/project/tools/cli.py, package]`.

## Pre-commit commands

```sh
packager hook install --pre-commit
packager hook uninstall --pre-commit
```

The hook runs the commands of `pre_commit` in the listed order before each commit in that repository. Each command is a list of arguments and runs in the root of the repository, without a shell. The first failure stops the commit. The list is read at each commit, so changes apply at once.

The commands see the working files, which can differ from what is staged. Files that a command changes are not staged again.

Packager does not replace a hook of another program. Add this line near the top of such a hook instead, before any `exec` or `exit`:

```sh
packager hook pre-commit || exit $?
```
