# Install Packager

## Requirements

- Crystal 1.23.0-dev or newer to compile Packager
- GNU `tar` and `gzip` for tar archives and installers
- Info-ZIP `zip` and `unzip` for ZIP creation and inspection
- POSIX shell, `tail`, `tar`, and `mktemp` on installer targets
- Optional: `gum` 2.x for interactive project initialization

The `shpeckman/json-schema` shard generates and validates the manifest schema. Install dependencies with `shards install`.

## Curl installer

Install the latest published release to `$HOME/.local/bin` without elevated privileges:

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | sh
```

The installer downloads the release's `.tar.gz` package, verifies its SHA-256 checksum, checks for missing shared libraries, and installs only `packager` under the user-local binary directory. Packages are published for Linux `x86_64` only; on other architectures, install from source. Set `PACKAGER_PREFIX` or `PACKAGER_BINDIR` for another location, `PACKAGER_TAG` for a specific release tag (v0.5.0 or later), or `PACKAGER_REPOSITORY` for a fork:

```sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | PACKAGER_PREFIX="$HOME/.packager-local" sh
curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh | PACKAGER_TAG=v0.7.1 sh
```

When Claude Code or pi is installed, the installer asks for each whether to add the [agent plugin](agent-plugin.md). It does not ask without a terminal, under `sudo`, or when the plugin is already there or needs a newer release. Set `PACKAGER_PLUGINS` to `yes` to add it without a question, or to `no` to skip it.

Release binaries are dynamically linked. Required shared libraries include glibc, OpenSSL `libcrypto`, PCRE2, Boehm GC, `libgcc_s`, and zlib. Build releases on the oldest supported Linux baseline to avoid introducing newer glibc requirements.

## Source installation

Install to `$HOME/.local/bin` without elevated privileges:

```sh
make install
```

Uninstall from the same user-local directory:

```sh
make uninstall
```

Set `PREFIX` to use a different user-local directory, using the same override for installation and removal:

```sh
make install PREFIX="$HOME/.packager-local"
make uninstall PREFIX="$HOME/.packager-local"
```

`BINDIR` overrides the complete binary directory. `DESTDIR` supports staged package installations without changing the configured runtime prefix:

```sh
make install DESTDIR=/tmp/packager-package PREFIX=/usr
# installs /tmp/packager-package/usr/bin/packager
```
