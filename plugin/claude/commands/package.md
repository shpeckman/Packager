---
name: package
description: Release the project with the release command of the user configuration
argument-hint: "[--level patch|minor|major] [--release | --no-release] [--local] [--dry-run]"
disable-model-invocation: true
---
Run this in the shell from the current directory:

```sh
packager package $ARGUMENTS
```

This releases the project: it can commit, tag, push and publish. Run it once, only with the options the user gave. Name the version and what was published. If it fails, show the end of the output, name the cause and stop: do not run it again.
