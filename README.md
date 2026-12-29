# Packager

Packager builds language-neutral Linux project packages from a JSON or YAML manifest. It produces deterministic `tar.gz` and `zip` archives plus self-contained `.run` installers. Dependency bundling is explicit and optional. The same manifest can define workflows that run alike on a workstation and in any CI system.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh
```

This installs the latest release for Linux `x86_64` to `$HOME/.local/bin`. For other locations, versions, and architectures, see [Install Packager](guides/install.md).

## Quick start

```sh
packager init /path/to/project --name my-app
cd /path/to/project
packager build
```

Artifacts and SHA-256 sidecars are written to `dist/`:

```text
my-app-0.1.0.tar.gz
my-app-0.1.0.tar.gz.sha256
my-app-0.1.0.zip
my-app-0.1.0.zip.sha256
my-app-0.1.0.run
my-app-0.1.0.run.sha256
```

A small `packager.yml` with a workflow:

```yaml
name: my-app
version: 0.1.0
formats: [tar.gz, zip, run]
files:
  - bin/**
entrypoint: bin/my-app
workflows:
  test:
    steps:
      - run: [make, test]
```

```sh
packager check
packager run test
```

## Guides

- [Install Packager](guides/install.md): requirements, curl installer, source installation
- [Manifest](guides/manifest.md): files, dependencies, packaging actions, platforms, workspaces, reproducibility
- [Workflows](guides/workflows.md): caching, matrix, parallel jobs, secrets, containers
- [Run workflows automatically](guides/automation.md): push hook, timers, runner
- [User configuration](guides/configuration.md): personal defaults and pre-commit commands
- [Continuous integration](guides/ci.md): GitHub Actions, GitLab CI, Tangled
- [Publish your project](guides/publishing.md): curl installer for your project, `.run` installer
- [Commands](guides/commands.md): every command and its options
- [Agent plugin](guides/agent-plugin.md): Packager in Claude Code and pi
- [Development](guides/development.md): build, test, and release Packager

## License

[MIT](LICENSE)
