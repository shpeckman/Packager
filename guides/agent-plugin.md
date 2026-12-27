# Agent plugin

`plugin/` holds a plugin for Claude Code and an extension for pi. Both use the installed `packager`, which must be newer than 0.11.0; workflow inputs and `merge` need 0.13.0. The [curl installer](install.md#curl-installer) offers to add them; to add them yourself:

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
| `/packager:stop`                                      | Stops the active run and lets Packager clean up        |
| `/packager:help`                                      | Lists these commands                                   |

- The panel shows the manifest, workflows, timers, runners, and the live output of the last run. It starts and stops runs, and hands a failed run to the agent. For a workflow with a required input it shows the command to type instead.
- The agent gets the tools `check`, `workflows`, `run`, `build`, `inspect`, `verify`, and `merge`, and the skill that `packager skill` prints. `run` and `build` execute commands from the manifest.
- After each edit of `packager.json` or `packager.yml` the manifest is checked, and the agent is told about an error.
- One run is active at a time in a session. The end of the session stops it. In Claude Code, `/clear` keeps it going and in the panel.
- Nothing starts by itself. The agent is told to install push hooks, timers, and runners, and to use `--status`, only when you ask for it.
