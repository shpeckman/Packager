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
```

Options on the command line win over the file, and the file wins over the built-in defaults. `packager config` shows the path and the values in effect (`--json` for scripts), `packager config --schema` prints a JSON Schema for editors. Settings that change the contents of a package belong in the [manifest](manifest.md).

- `container` and `status` apply only to runs of a commit, such as `--clean`, push hooks, and runners. `status` is skipped when the remote is not on GitHub or GitLab. A status is visible to others.
- `--no-container` and `--no-status` turn the configured values off, `--jobs 1` runs one workflow at a time, and `--no-user-config` ignores the file for a run.
- Push hooks, timers, and runners store the values when they are installed. Install them again after a change. Timers installed by version 0.14.1 or older read the file at every run until they are installed again.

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
