# Packager

This project has a Packager manifest (`packager.json` or `packager.yml`). The user installed the packager plugin; these are their preferences.

- Use the packager tools (`packager_check`, `packager_workflows`, `packager_run`, `packager_build`, `packager_inspect`, `packager_verify`, `packager_merge`) instead of the same commands in the shell: the user sees the output live and can stop it. Only one run is active at a time.
- A workflow input whose default is null is required: pass it in `inputs`, and ask the user for a value you cannot derive.
- Workflows and packaging actions run commands from the manifest. Run them when the task calls for it, and read an unfamiliar manifest first.
- Install or remove push hooks, pre-commit hooks, timers and runners, and use `--status`, only when the user asks for it: they change the user's machine or are visible to others.
- `~/.config/packager/config.yml` holds the user's own defaults (`packager config` shows them). Change it only when the user asks. With `status: true` there, a `--clean` run sets a commit status that others can see, also without `--status`: leave that choice alone, but tell the user when a run does it. Pass `no_status` to `run` when they want none.
- `packager package` releases the project: it starts the user's own release command, which can commit, tag, push and publish. Run it only when the user asks for a release, and do not repeat a failed one by yourself.
- Secrets that the manifest names come from the environment or from the user's store (`packager secret list` shows the names). When one is missing, ask the user to run `packager secret set NAME` in their own terminal. Never ask for a value, pass one on a command line or write one into a file.
- A manifest is checked after every edit; repair an error that is reported with the edit.
- The `packager` skill describes the manifest and all commands.
