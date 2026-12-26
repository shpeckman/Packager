# Development

## Build

```sh
shards install
shards build --release
# or
make build
```

Run `make test` for the spec suite and `make clean` to remove build and release artifacts.

## Tests

```sh
crystal spec
packager run test --clean
```

The workflow `test` in `packager.json` checks the formatting and runs `make test`, with `--clean` in a temporary checkout of the last commit.

The checks of the agent plugin need [Bun](https://bun.sh) and Claude Code:

```sh
cd plugin
bun test pi/tests
claude plugin test .
```

## Release

Packager packages itself with its own `packager.json`:

```sh
make test
make build
bin/packager build
```

Do not skip `make build`: a running `bin/packager` from an older version would write its own, older `.run` installer.

`dist/` then contains `Packager-VERSION.run`, `Packager-VERSION.tar.gz`, and `Packager-VERSION.zip`, each with a `.sha256` sidecar. Upload all six files to the GitHub release with the tag `vVERSION`.

Keep these names: the curl installer builds its URLs from the tag. It is served from the `main` branch, so changes to `install.sh` take effect when they are merged and must keep working with the latest published release.
