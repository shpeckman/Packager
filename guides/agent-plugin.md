# Agent plugin

`plugin/` holds a plugin for Claude Code and an extension for pi. Both use the installed `packager`, which must be newer than 0.11.0; workflow inputs and `merge` need 0.13.0, stored secrets and releases 0.16.0. The [curl installer](install.md#curl-installer) offers to add them; to add them yourself:

In Claude Code 2.1.275 or later:

```
/plugin install packager --marketplace shpeckman/Packager
```

In pi, from the repository or from a clone:

```sh
pi install git:github.com/shpeckman/Packager
pi install ./plugin
```

| Command                                               | Effect                                                 |
|-------------------------------------------------------|--------------------------------------------------------|
| `/packager:panel`                                     | Opens or closes the panel, in pi also with `alt+k`     |
| `/packager:check`                                     | Validates the manifest and lists what it defines       |
| `/packager:init [PROJECT]`                            | Has the agent create a manifest that fits the project  |
| `/packager:run [NAME] [--input NAME=VALUE] [--clean]` | Runs a workflow, or lists the workflows without a name |
| `/packager:build`, `/packager:ci`                     | Builds all formats, with `ci` also verifying them      |
| `/packager:package [--level LEVEL] [--release]`       | Releases the project with your release command         |
| `/packager:inspect ARTIFACT`                          | Shows the contents of a built package                  |
| `/packager:verify ARTIFACT...`                        | Checks built packages                                  |
| `/packager:merge ARTIFACT...`                         | Combines packages of several machines into one release |
| `/packager:stop`                                      | Stops the active run and lets Packager clean up        |
| `/packager:help`                                      | Lists these commands                                   |

- The agent gets the tools `check`, `workflows`, `run`, `build`, `inspect`, `verify`, and `merge`, and the skill that `packager skill` prints. `run` and `build` execute commands from the manifest.
- After each edit of `packager.json` or `packager.yml` the manifest is checked, and the agent is told about an error.
- One run is active at a time in a session. The end of the session stops it. In Claude Code, `/clear` keeps it going and in the panel.
- Nothing starts by itself. The agent is told to install hooks, timers, and runners, and to use `--status`, only when you ask for it.
- In Claude Code, commands such as `/packager:panel` wait until Claude has finished its turn. `/packager-panel` and `/packager-stop`, with a hyphen, do the same as `/packager:panel` and `/packager:stop` but run at once while Claude works.

## Panel

The panel shows the manifest, its workflows, timers, runners, hooks and your user configuration, and the live output of the active run.

- **Workflows:** each workflow has a page with its inputs, secrets and options, such as a clean checkout, a revision, a container or the number of jobs. It starts the workflow or shows a dry run. A required input must be filled in first, and secrets that are neither set nor stored are named with the command that stores them. The panel never asks for a value.
- **Packages:** the build page selects formats and platforms, and whether to verify the result. The artifacts page lists the output folder with sizes and checksums, and inspects, verifies or merges the packages you select.
- **Release:** with a [release command](configuration.md#release-command) in your configuration, the release page selects the level and whether to publish. It starts only after you confirm, and the agent has no tool for it.
- **Runs:** the last runs of the session stay available with the end of their output. Each can be run again, and a failed run can be handed to the agent.
- **Automation:** timers, runners and the push hook can be installed and removed. The panel shows the exact command and runs it only after you confirm. It does not remove files that were changed by hand, or a push hook that Packager did not write. The push hook appears only when the installed `packager` has `packager hook show`, the pre-commit hook and the user configuration only when it has `packager config`. The pre-commit hook can be installed once your configuration lists `pre_commit` commands.
- **Failures:** while the project has timers or runners, their state is read once a minute, and a run that fails is reported. "fix" reads the end of its log from the user journal and hands it to the agent.
- **Suggestions:** when the project has a known build file, such as `Cargo.toml` or `go.mod`, and no workflow for tests or formatting, the panel offers to have the agent add one.
