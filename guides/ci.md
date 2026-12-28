# Continuous integration

`packager ci` builds, checks, and only then runs post-packaging actions, so nothing is signed or uploaded from a failed check:

```sh
packager ci
packager ci --reproducible
packager ci --tag v1.2.0
```

It accepts every `packager build` option and runs these steps in order:

1. Validate the manifest. With `--tag`, fail unless the tag is the manifest version, with or without a leading `v`. No action has run yet.
2. Run pre-packaging actions and build every selected format, for each platform.
3. Verify every artifact and its checksum sidecar.
4. With `--reproducible`, run pre-packaging actions and packaging again, then compare SHA-256 digests. The second build is discarded.
5. Run post-packaging actions.

A failed check exits with status 1 and leaves the artifacts in the output directory for debugging.

The second build uses the same working tree. If a pre-packaging command skips work that is already done, as `make` does, the check covers packaging but not compilation. Use a clean build command to cover both.

## GitHub Actions

Inside a GitHub Actions job, `packager ci` also reports failures as error annotations, adds an artifact table to the job summary, and sets the step outputs `name`, `version`, and `artifacts` (one absolute path per line), plus `install_script` if the build wrote `install.sh`. With Packager installed on the runner:

```yaml
- id: package
  run: packager ci --reproducible
- uses: actions/upload-artifact@v4
  with:
    path: ${{ steps.package.outputs.artifacts }}
```

`artifacts` lists only the packages. Each checksum sidecar is next to its package, at the same path plus `.sha256`; upload those too if a later job runs `packager verify --require-checksum`.

Pass the tag only in jobs triggered by a tag. On branch pushes `GITHUB_REF_NAME` is the branch name, so the check would fail:

```yaml
- if: github.ref_type == 'tag'
  run: packager ci --tag "$GITHUB_REF_NAME"
```

`packager run` works in jobs too. It puts each step in a collapsible log group and reports a failed step as an error annotation:

```yaml
- run: packager run test
```

On GitHub Actions, GitHub provides triggers, runners, and the values of secrets. Pass those that a workflow or `package` declares in the step's `env`. To run a workflow without GitHub Actions, use the [push hook](automation.md#push-hook), a [timer](automation.md#timers) or a [runner](automation.md#runner).

### Install Packager in a job

`PACKAGER_TAG` pins the version, `PACKAGER_PLUGINS=no` leaves out the editor and agent plugins:

```yaml
- run: |
    curl -fsSL https://raw.githubusercontent.com/shpeckman/Packager/main/install.sh |
      PACKAGER_TAG=vVERSION PACKAGER_PLUGINS=no sh
    echo "$HOME/.local/bin" >> "$GITHUB_PATH"
```

### Platforms on separate runners

Build each platform on its own runner with `packager ci --platform PLATFORM` and upload `dist/` as an artifact. In a later job, download all of them into one `dist/` directory and write `install.sh` and `SHA256SUMS`:

```yaml
- run: packager merge dist/*.run
```

## GitLab CI

Inside a GitLab CI job, `packager ci` and `packager run` put their steps in collapsible log sections. Packager sets no job outputs there; collect the packages by path. With Packager installed on the runner and `dist` as the output directory:

```yaml
package:
  script:
    - packager ci --reproducible
  artifacts:
    paths: [dist/]

package-tag:
  rules:
    - if: $CI_COMMIT_TAG
  script:
    - packager ci --tag "$CI_COMMIT_TAG"
```

## Tangled

`packager ci` and `packager run` work in Tangled pipelines with plain log output. To check a tag, add `.tangled/workflows/package.yml` with a trigger for tags only:

```yaml
when:
  - event: push
    tag: ["v*"]

engine: nixery

steps:
  - name: Package
    command: packager ci --tag "$TANGLED_REF_NAME"
```

The example assumes that Packager and your build tools are available in the pipeline. In a workflow that also runs for branches, pass `--tag` only when `TANGLED_REF_TYPE` is `tag`.
