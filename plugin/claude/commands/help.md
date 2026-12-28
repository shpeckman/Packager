---
name: help
description: Show the packager plugin's commands
---
Reply with exactly the help text below in one `text` code block, and nothing else.

```text
packager: build, test and package the project from its manifest

PROJECT
  /packager:panel            open or close the panel: workflows, builds, artifacts,
                             timers, runners, hooks, user configuration and the last runs
  /packager-panel            the same, at once while Claude works
  /packager:check            validate the manifest and list what it defines
  /packager:init [PROJECT]   create a manifest that fits the project

RUNS (one at a time, output in the panel)
  /packager:run              list the workflows
  /packager:run NAME         run a workflow; --clean uses a checkout of the last commit
                             --input NAME=VALUE sets a workflow input
                             --no-container, --no-status and --no-user-config
                             override the user configuration
  /packager:build            build all formats
  /packager:ci               build and verify
  /packager:package          release the project with your release command:
                             --level patch|minor|major, --release or --no-release
                             to publish a release or not, --local to only build
  /packager:stop             stop the active run
  /packager-stop             the same, at once while Claude works

PACKAGES
  /packager:inspect FILE     show the contents of a built package
  /packager:verify FILE...   check built packages
  /packager:merge FILE...    combine packages of several machines into one release

The agent has the same abilities as tools, except for releases. Store a secret
that the manifest names in your own terminal: packager secret set NAME. A manifest is checked after every edit.
Hooks, timers and runners are installed only when you ask for them or confirm
it in the panel.
```
