---
name: check
description: Validate the manifest and show the project's workflows, timers and runners
argument-hint: "[PROJECT] [--config PATH]"
---
Run this in the shell from the current directory and show its output:

```sh
packager check $ARGUMENTS
```

If it reports an error, name its cause in the manifest. Change the manifest only when the user asks for it.
