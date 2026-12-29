# Commands

Validate the manifest without building or running actions:

```sh
packager check
packager check --json
```

List the members of a [workspace](manifest.md#workspaces), or only those that a branch affects:

```sh
packager workspace
packager workspace --since origin/main --json
```

The JSON array holds `name`, `version`, `path`, and `needs` of each member.

Build all manifest formats:

```sh
packager build
```

Build selected formats and choose output location:

```sh
packager build --format tar.gz --format run --output build/packages
packager build -f tar.gz,zip
packager build --platform aarch64
```

Use an alternate manifest:

```sh
packager build --config packaging/release.json
packager build --config packager.yml
```

List the built artifacts as JSON:

```sh
packager build --json
```

The document holds `name`, `version`, and `artifacts` with `format`, `path`, `bytes`, `sha256`, and, if the manifest declares platforms, `platform`. If the build wrote `install.sh`, it also holds `install_script` and `install_command`. Action output and logs go to standard error.

Run a workflow from the manifest:

```sh
packager run --list
packager run test
packager run test path/to/project --config packager.yml
packager run test --clean
packager run test --revision v1.0.0
packager run test --jobs 4
packager run test --clean --status
packager run test --clean --container IMAGE
packager run vendor --input tag=v1.2.0
packager hook install test
packager hook install --rules
packager hook uninstall
packager hook install --pre-commit
packager hook uninstall --pre-commit
packager hook show --json
packager hook show --pre-commit --json
packager timer install test --schedule daily
packager timer list
packager timer uninstall test
packager runner install test --branch main
packager runner list
packager runner uninstall test
```

Add `--json` to `packager run --list`, `packager timer list`, or `packager runner list` for a machine-readable array.

Store the secrets of a project, and release it with your own command:

```sh
packager secret set REGISTRY_TOKEN
packager secret list --json
packager secret unset REGISTRY_TOKEN
packager secret exec REGISTRY_TOKEN -- ./publish.sh
packager package --dry-run
packager package --level minor --release
packager package --local
```

See [Secrets](configuration.md#secrets) and [Release command](configuration.md#release-command).

Export the manifest schema:

```sh
packager schema --output packager.schema.json
packager config
packager config --json
packager config --schema
```

Print the embedded agent skill document from any working directory:

```sh
packager skill
```

Inspect archive contents:

```sh
packager inspect dist/my-app-1.2.0.tar.gz
packager inspect dist/my-app-1.2.0.zip --json
packager inspect dist/my-app-1.2.0.run
```

Use `--json` for machine-readable artifact metadata and entries.

Verify archive integrity and its checksum sidecar when present:

```sh
packager verify dist/my-app-1.2.0.tar.gz
packager verify dist/my-app-1.2.0.tar.gz --require-checksum
packager verify dist/*.tar.gz dist/*.zip dist/*.run
```

`--require-checksum` makes a missing sidecar a verification failure for CI and release checks. With several artifacts, every one is checked and all failures are reported.

## Merge separately built packages

```sh
packager merge dist/*.run
```

`merge` verifies packages of the current manifest version, together with their sidecars, and writes `SHA256SUMS` next to them. If the manifest has a `repository` and the `run` format, it also writes `install.sh`, which needs the `.run` package of every declared platform. Nothing is rebuilt. All artifacts must be in one directory. `--project` and `--config` select the manifest, `--json` prints the result as JSON.
