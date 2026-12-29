# Manifest

Packager accepts `packager.json` and `packager.yml`; explicit `--config` paths also accept `.yaml`. Auto-discovery requires exactly one default manifest. When both JSON and YAML exist, select one with `packager build --config packager.yml`. `packager init` creates JSON by default, while replacing an existing YAML manifest preserves YAML output.

A YAML manifest uses the same fields, schema validation, and semantic checks:

```yaml
$schema: ./packager.schema.json
name: my-app
version: 1.2.0
formats: [tar.gz, zip, run]
files:
  - bin/**
  - share/**
entrypoint: bin/my-app
actions:
  pre-packaging:
    - [shards, build, --release]
```

`packager init` creates a starting manifest. A complete JSON example:

```json
{
  "$schema": "./packager.schema.json",
  "name": "my-app",
  "version": "1.2.0",
  "description": "Example application",
  "license": "MIT",
  "repository": "OWNER/NAME",
  "formats": ["tar.gz", "zip", "run"],
  "files": [
    "bin/**",
    "lib/**",
    "share/**",
    "assets/**",
    "README.md",
    "LICENSE"
  ],
  "excludes": [
    ".git",
    ".git/**",
    "dist",
    "dist/**",
    "**/*.tmp"
  ],
  "entrypoint": "bin/my-app",
  "dependencies": {
    "bundle": true,
    "files": [
      {
        "source": "vendor/example",
        "destination": "lib/example"
      },
      {
        "source": "third_party/licenses.txt",
        "destination": "share/doc/my-app/third-party-licenses.txt"
      }
    ]
  },
  "installer": {
    "prefix": "/opt/my-app"
  },
  "actions": {
    "pre-packaging": [
      ["shards", "build", "--release"]
    ],
    "post-packaging": [
      ["scripts/sign-artifacts", "dist"]
    ]
  }
}
```

## Workspaces

A repository with several packages lists their directories in the manifest at its top. Each package has its own manifest:

```yaml
# packager.yml
name: demo
version: 1.0.0
files: [README.md]
workspace:
  members: [packages/*, tools/cli]
```

```yaml
# packages/app/packager.yml
name: app
version: 2.1.0
files: [bin/**]
needs: [core]
```

```sh
packager workspace
packager workspace --since origin/main
packager build packages/app
```

- `members` takes directories and patterns, such as `packages/*` or `**/*` for every level. Directories without a manifest are skipped, but each entry has to match at least one member.
- `needs` names other members. Unknown names, cycles, and two members with the same name are errors, which `packager check` reports too.
- `packager workspace` lists each member after those it needs, which is the order to build them in. `build` and `run` handle one package at a time.
- `--since REV` lists the members that changed since the current branch left `REV`, with uncommitted and untracked files, and the members that need them. A changed file outside of all members affects every member.
- To run workflows on push only for some directories, use [`paths`](automation.md#push-rules).

## Create a manifest

```sh
packager init PROJECT --name my-app
```

Initialization uses gum automatically when running in a real terminal. Use `--no-interactive` to write the default manifest in a terminal; non-TTY execution remains non-interactive automatically. `--interactive` explicitly forces interactive behavior and therefore requires a terminal.

```sh
packager init /path/to/project --no-interactive
```

Interactive prompts cover metadata, artifact formats, entrypoint, dependency mappings, installer prefix, and packaging actions. `--name` and `--version` supply editable defaults. Existing manifests require confirmation before replacement unless `--force` is present. All other commands remain non-interactive and do not require gum.

The new manifest selects `bin/`, `lib/`, `share/`, and `assets/`. If the project has a `README.md` or `LICENSE`, it is mapped to `share/doc/NAME/` through `dependencies.files`, so that installing into a shared prefix does not replace the documents of other programs. A document that the package already has there is not mapped again, and one that cannot be placed there because a file is in the way is selected at the package root.

Documents that you add later need a mapping of their own. If a packaging action creates a document in `share/doc/NAME/`, remove its mapping, because two sources for one package path fail the build.

## JSON Schema

Export the draft 2020-12 schema for editor completion and validation:

```sh
packager schema > packager.schema.json
# or
packager schema --output packager.schema.json
```

The schema is generated from `Packager::Manifest`, with explicit constraints for defaulted fields, artifact formats, source arrays, action commands, workflows, and closed nested objects. YAML is converted to JSON-compatible data, then receives the same validation. Builds report up to 20 violations with JSON Pointer locations. Semantic checks that require filesystem or path context remain in Packager.

## File selection

- `files` contains project-relative glob patterns. Matching directories, including empty directories, are copied recursively while preserving paths relative to the project root.
- `excludes` contains project-relative glob patterns. Excluding a directory skips its complete subtree, including when a nested file matches a `files` pattern directly.
- The selected output directory is automatically excluded, even when it is not named `dist`. It must not be the project root.
- `entrypoint` is optional. When present, it must name a selected executable file.
- Symbolic links and special files are rejected. Every source path component is checked, including symlinked ancestors, and canonical paths must remain inside the project root.
- Every selected source and dependency must remain inside the project root. Sources are revalidated immediately before staging.

## Dependencies

Language-neutral packaging cannot safely infer dependencies. Set `dependencies.bundle` to `true` and map each project-local file or directory explicitly. A source file maps to its exact destination; a source directory maps recursively below its destination. When `bundle` is `false`, mappings are ignored.

## Packaging actions

`actions.pre-packaging` and `actions.post-packaging` contain ordered argument-array commands. Each command runs once per `packager build` or `packager ci`, except that `packager ci --reproducible` runs pre-packaging actions twice and [platforms](#platforms) repeat them. Commands run directly from the project root without implicit shell interpretation. Use an explicit shell command such as `["sh", "-c", "..."]` only when shell syntax is required. Interactive initialization collects executables and arguments separately, preserving spaces without quoting rules.

- Pre-packaging actions run after creating the output directory but before source collection. Generated binaries and other selected files therefore enter the package.
- Post-packaging actions run after every selected format and SHA-256 sidecar has been written. Prefer detached signatures over modifying artifacts, which would invalidate their sidecars.
- Standard input is closed. Standard output and error are forwarded, and every command is logged before execution.
- The first nonzero exit stops the build. A pre-packaging failure prevents new artifact creation; a post-packaging failure leaves completed artifacts and checksums in place.

Actions inherit the current environment plus these overrides:

| Variable             | Value                                                                 |
|----------------------|-----------------------------------------------------------------------|
| `PACKAGER_PHASE`     | `pre-packaging` or `post-packaging`                                   |
| `PACKAGER_PROJECT`   | Absolute project root                                                 |
| `PACKAGER_OUTPUT`    | Absolute artifact output directory                                    |
| `PACKAGER_NAME`      | Manifest package name                                                 |
| `PACKAGER_VERSION`   | Manifest package version                                              |
| `PACKAGER_FORMATS`   | Comma-separated selected formats, including CLI overrides             |
| `PACKAGER_PLATFORMS` | Comma-separated selected platforms; empty when none are declared      |
| `PACKAGER_PLATFORM`  | Platform being built; empty without one and during post-packaging     |
| `PACKAGER_ARTIFACTS` | Newline-separated absolute artifact paths; empty during pre-packaging |

### Release and secrets

```yaml
package:
  release: true
  secrets: [SIGNING_KEY]
```

- `secrets` names environment variables that the packaging actions and the [release command](configuration.md#release-command) need. The manifest never contains their values. They come from the environment or from [stored secrets](configuration.md#secrets), and are replaced by `***` in the output.
- A missing secret stops `packager build` and `packager ci` before the first action. A manifest without actions needs none for a build.
- `release` makes `packager package` publish a release by default.
- Packager 0.15.1 and older reject manifests with `package`.

**Trust boundary:** actions and workflow steps execute arbitrary programs with the current user's permissions. Review manifests before building untrusted projects or running their workflows.

## Platforms

`platforms` lists the machine architectures that get their own packages: `x86_64`, `aarch64`, and `riscv64`, named as `uname -m` prints them.

```yaml
platforms: [x86_64, aarch64]
actions:
  pre-packaging:
    - [sh, -c, './build.sh --target "$PACKAGER_PLATFORM"']
```

- Packages are named `NAME-VERSION-PLATFORM.FORMAT`. Without `platforms`, they are named `NAME-VERSION.FORMAT`.
- For each platform in turn, Packager runs the pre-packaging actions, collects the files, and builds every format. Post-packaging actions run once, after all platforms. Nothing is published unless every platform succeeds; until then, finished packages wait in a private directory below `$TMPDIR` or `/tmp`.
- Packager does not cross-compile. The actions must build for `$PACKAGER_PLATFORM` and replace the files of the previous platform, because all platforms share the project directory. The build fails when `entrypoint` is an ELF program for another machine; other files are not checked.
- `--platform` builds only some of the declared platforms.
- The `.run` installer of a platform refuses to install on other machines, even with `--force`. `--list` and `--verify` work everywhere.
- Packager 0.7.1 and older reject manifests with `platforms`.

## Reproducibility

With identical archive-tool versions, selected contents, paths, executable bits, manifest metadata, and Packager version, builds produce byte-identical artifacts. Files are sorted, non-executable modes become `0644`, executable modes become `0755`, ownership is normalized, and timestamps are fixed at `2000-01-01 00:00:00 UTC`. Archiver option environment variables are cleared, ZIP builds use UTC, and temporary workspaces are private to the current user.

Artifacts and sidecars are staged privately and published only after every selected format builds successfully. A later format failure leaves previously published artifacts unchanged. Post-packaging actions run after publication, so their failures leave the completed artifact set in place.
