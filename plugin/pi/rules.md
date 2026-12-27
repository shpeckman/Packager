# Packager

This project has a Packager manifest (`packager.json` or `packager.yml`). The user installed the packager plugin; these are their preferences.

- Use the packager tools (`packager_check`, `packager_workflows`, `packager_run`, `packager_build`, `packager_inspect`, `packager_verify`, `packager_merge`) instead of the same commands in the shell: the user sees the output live and can stop it. Only one run is active at a time.
- A workflow input whose default is null is required: pass it in `inputs`, and ask the user for a value you cannot derive.
- Workflows and packaging actions run commands from the manifest. Run them when the task calls for it, and read an unfamiliar manifest first.
- Install or remove push hooks, timers and runners, and use `--status`, only when the user asks for it: they change the user's machine or are visible to others.
- A manifest is checked after every edit; repair an error that is reported with the edit.
- The `packager` skill describes the manifest and all commands.
