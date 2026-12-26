---
name: init
description: Create a Packager manifest that fits this project
argument-hint: "[PROJECT]"
---
Create a Packager manifest for the project in `$ARGUMENTS`, or in the current directory when that is empty.

1. Stop when the project already has `packager.json` or `packager.yml`, and say so.
2. Read how the project is built and tested: its build files, scripts and README.
3. Create the manifest:

```sh
packager init $ARGUMENTS --no-interactive
```

4. Edit it to fit: the files to package, the build command as a `pre-packaging` action, the entrypoint, and a `test` workflow with the project's own test commands. Do not invent commands that the project does not have.
5. Run `packager check` on it and repair what it reports.

Do not build, run workflows, or install hooks, timers or runners. Show the manifest and name what the user should decide.
