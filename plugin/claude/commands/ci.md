---
name: ci
description: Build and verify the project's packages with live output
argument-hint: "[--reproducible] [--tag TAG]"
---
Run this in the shell from the current directory:

```sh
packager ci $ARGUMENTS
```

Name the artifacts that were verified. If it fails, show the end of the output and name the cause.
