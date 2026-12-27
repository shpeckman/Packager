---
name: run
description: Run a workflow from the manifest with live output
argument-hint: "[NAME] [--input NAME=VALUE] [--clean] [--jobs N] [--container IMAGE] [--no-container] [--no-status] [--no-user-config]"
---
Run this in the shell from the current directory:

```sh
packager run $ARGUMENTS
```

Without a name, run `packager run --list` instead and show the workflows. If it fails, show the end of the output and name the cause.
