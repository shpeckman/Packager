# Publish installers

## Install command for your project

Set `repository` to the repository that holds your releases:

```json
"repository": "OWNER/NAME"
```

| Releases on | `repository`                                        |
|-------------|-----------------------------------------------------|
| GitHub      | `OWNER/NAME` or `https://github.com/OWNER/NAME`     |
| GitLab      | `https://gitlab.com/GROUP/NAME`, subgroups included |
| Tangled     | `https://tangled.org/HANDLE/NAME`                   |

Self-managed GitLab servers are not supported.

`packager build` then also writes `install.sh` to the output directory and prints the command that runs it, here for GitHub:

```sh
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh
```

Upload `install.sh` to the release together with the `.run` files. The release tag must be the version, with or without a leading `v`. Packager does not upload anything itself:

- On GitLab, `glab release create TAG FILES...` uploads the files and links them under their names. A release link made by hand needs a `direct_asset_path` of `/FILENAME`, or the download fails with a 404.
- On Tangled, push the tag, then run `tangled artifact upload --tag TAG FILES...`. The install command uses the newest tag, so it fails until that tag has its files. Tangled warns that uploaded files may be garbage collected after some time.

The script downloads the `.run` package of the machine, checks it against the SHA-256 recorded at build time, and installs it to `~/.local`. If the entrypoint lacks shared libraries, it lists them and installs nothing. Options after `sh -s --` go to the `.run` installer:

```sh
# Upgrade, also replacing changed files
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh -s -- --force
# Install somewhere else
curl -fsSL https://github.com/OWNER/NAME/releases/latest/download/install.sh | sh -s -- --prefix /opt/demo
```

- The repository must be public; downloads from a private one fail with a 404.
- `formats` must include `run`.
- A build that leaves out `run` or a declared platform writes no `install.sh`, because the script would miss packages. When platforms are built on separate machines, collect the packages in one directory and run [`packager merge`](commands.md#merge-separately-built-packages) there.
- Packager does not replace an `install.sh` it did not generate; the build fails instead.
- `install.sh` has no checksum sidecar and is not in the artifact list.
- Packager 0.8.0 and older reject manifests with `repository`. Packager 0.9.1 and older accept only `OWNER/NAME`.

## Linux installer

The `.run` artifact embeds the complete `tar.gz` payload. It does not need Packager on the target machine.

```sh
./my-app-1.2.0.run --verify
./my-app-1.2.0.run --list
./my-app-1.2.0.run
./my-app-1.2.0.run --prefix "$HOME/.local"
./my-app-1.2.0.run --force
./my-app-1.2.0.run --uninstall
```

The configured prefix must be absolute. Installation copies package paths below that prefix. For example, `bin/my-app` becomes `/opt/my-app/bin/my-app` with the example configuration. Use suitable privileges for system directories.

The installer records its files with their SHA-256 in `share/packager/NAME.receipt` below the prefix. Installing again or upgrading replaces recorded files that are unchanged. If other files exist at the same paths, or recorded ones were edited, the installer lists them and stops without changing anything; `--force` replaces them. Files identical to the packaged ones are accepted, so an interrupted installation can be repeated. Installations by Packager 0.12.0 and older have no receipt, so their first upgrade needs `--force`. Recorded files that a new version no longer contains are removed, with the directories that this leaves empty. A directory in the place of a packaged file always stops the installation.

`--uninstall` removes the recorded files, the receipt, and the directories that the installer created and that are now empty. It uses only the receipt, so the installer of any version works; pass the same `--prefix`. Neither an upgrade nor `--uninstall` removes files that were changed since the installation or that another package has recorded; changed ones are listed.

In a prefix that several programs share, such as `/usr/local` or `~/.local`, a `README.md` or `LICENSE` at the package root collides with that of another program. Map such files to `share/doc/NAME/` with `dependencies.files` instead of selecting them in `files`.

Before modifying files, the installer verifies the embedded archive and scans every destination path. It rejects the prefix or any existing destination component that is a symbolic link. Archive-listing failures abort installation before the prefix is created. A directory that the installer needs to write to but cannot also stops it before any change. Installed file modes are `0644` and `0755`, independent of the caller's umask. Existing directories keep their mode and owner. Do not install into trees writable by untrusted users; pathname checks cannot eliminate concurrent filesystem replacement races.
