# Workflows

Workflows are named command sequences that run the same way on a workstation and in any CI system:

```yaml
workflows:
  test:
    description: Run the test suite
    steps:
      - run: [make, test]
  release:
    needs: [test]
    env:
      MODE: release
    steps:
      - name: Build
        run: [make, all]
        directory: native
      - name: Package
        run: [packager, ci, --reproducible]
```

```sh
packager run --list
packager run release --dry-run
packager run release
packager run release --clean
```

- `needs` names workflows to run first. Each workflow runs once, in the listed order.
- `run` is an argument array without implicit shell interpretation. Use `["sh", "-c", "..."]` when shell syntax is necessary.
- The executable name `packager` means the running Packager binary. Such a step does not inherit `--config`; pass it in the step when needed.
- `directory` is relative to the project root, which is the default.
- `env` can be set on a workflow and on a step; the step wins. Values must be strings, so quote numbers and booleans: `PORT: "8080"`. Names starting with `PACKAGER_` are reserved.
- A needed workflow uses its own `env`, not the one of the workflow that needs it.

Every step receives `PACKAGER_PROJECT`, `PACKAGER_NAME`, `PACKAGER_VERSION`, `PACKAGER_WORKFLOW`, and `PACKAGER_ENV`. Standard input is closed.

Unknown `needs`, dependency cycles, and invalid steps are manifest errors, so nothing runs and `packager check` reports them. `packager build` and `packager ci` never start workflows.

To run workflows on every push, on a schedule, or for new commits, see [Run workflows automatically](automation.md).

Packager 0.5.0 and older reject manifests that contain `workflows`. Later versions reject the workflow fields they do not know yet, so update Packager wherever the manifest is used before adding new ones.

## Failures and timeouts

```yaml
workflows:
  test:
    steps:
      - run: [make, test]
        timeout: 600
      - run: [make, lint]
        continue-on-error: true
      - run: [sh, -c, "cat logs/*.log"]
        when: failure
      - run: [docker, compose, down]
        when: always
```

- After a failed step, the workflow runs only its remaining steps with `when: failure` or `when: always`. The default is `when: success`.
- `continue-on-error: true` reports a failed step and carries on as if it had succeeded.
- `timeout` is a limit in seconds. The step and the processes it started are stopped, and the step counts as failed. It needs `setsid` from util-linux, and such a step has no controlling terminal, so it cannot ask for a password.
- A missing `directory` or program is a failed step too.
- Workflows that need a failed one are skipped. Other workflows still run.
- The run ends with exit status 1 and the first failure. An interrupted run stops the current step with its running child processes and exits with 128 plus the signal number. Without a `timeout`, a daemon that has detached from the step keeps running.

## Clean checkouts

`--clean` runs the workflow in a temporary checkout of the last commit, so uncommitted, untracked, and ignored files cannot hide a problem. `--revision REV` does the same for another commit. The manifest comes from that commit too.

The checkout is removed afterwards **with everything written to it**, including `dist/`. Only [cached directories](#caching) are kept for later runs. Write results that must survive to an absolute path outside the project. Submodules are not checked out. `--config` must name a file inside the repository.

## Caching

A clean checkout starts without installed dependencies. `cache` keeps directories between clean runs:

```yaml
workflows:
  test:
    cache:
      directories: [lib]
      key: [shard.lock]
    steps:
      - run: [shards, install]
      - run: [crystal, spec]
```

`directories` are stored after the workflow passes and restored before its first step as long as the contents of the `key` files stay the same. Both lists name paths relative to the project root, without wildcards.

- Only runs with `--clean` or `--revision` use the cache, and push hooks, timers and runners that run this way. Other runs neither read nor write it.
- Each manifest, workflow, matrix combination, and container image has its own entries. An entry never changes: with the same key files, later runs restore the same contents.
- Nothing is stored after a run in which a step failed, even one with `continue-on-error`.
- If one of the directories exists before the first step, because another workflow or matrix combination of the same run made it, the cache is neither read nor written.
- Upgrading a compiler or a system library does not change the key. Add a file that names the version to `key`, or delete the cache.
- The checkout has a different path in every run, so absolute paths inside cached files are out of date.
- A key file that does not exist, or a directory that contains committed files, fails the workflow before its first step. Problems with the cache itself are only warnings.
- Cached files are not encrypted. Do not cache secrets.

The cache is in `$XDG_CACHE_HOME/packager/workflows`, by default `~/.cache/packager/workflows`. Runs that use the cache remove entries unused for 30 days, and all but the three most recently used of each workflow and matrix combination. The directory is safe to delete while no workflow is running.

## Matrix

A workflow with a `matrix` runs once for each combination of its values:

```yaml
workflows:
  test:
    matrix:
      python: ["3.9", "3.13"]
      mode: [debug, release]
    env:
      MODE: "{matrix.mode}"
    steps:
      - run: ["python{matrix.python}", -m, pytest]
```

- `{matrix.KEY}` is replaced in `run`, `name`, `directory`, `env` values, and `cache` paths. A key that the matrix does not declare is a manifest error. Other braces stay as they are.
- Values must be strings on one line, so quote numbers: YAML reads `3.10` as `3.1`. A matrix has at most 256 combinations.
- A failed combination does not stop the others, but workflows that need this one are skipped.

## Inputs

`inputs` declares values that are given on the command line:

```yaml
workflows:
  vendor:
    inputs:
      tag: { description: Release to import }
      target: { default: ext }
    steps:
      - run: [scripts/vendor, "{input.tag}", "{input.target}"]
```

```sh
packager run vendor --input tag=v1.2.0
```

- An input without `default` is required.
- `{input.NAME}` is replaced in the same places as `{matrix.KEY}`.
- Values must not contain line breaks. They are visible in the output, so use `secrets` for confidential values.

## Parallel jobs

`packager run NAME --jobs N` runs up to `N` workflows and matrix combinations at the same time, as soon as those they need have succeeded. The default is 1, in the listed order; the [user configuration](configuration.md) can change it. The output of each one is printed as a whole when it ends.

Parallel jobs share the project directory, so they must not write the same paths.

## Passing variables between steps

A step sets variables for the later steps of its workflow by appending to the file named by `PACKAGER_ENV`:

```yaml
workflows:
  release:
    steps:
      - run: [sh, -c, 'echo "COMMIT=$(git rev-parse HEAD)" >> "$PACKAGER_ENV"']
      - run: [sh, -c, 'echo "Building $COMMIT"']
```

A value with several lines is written between two delimiter lines:

```sh
{ echo "NOTES<<END"; git log -5 --oneline; echo "END"; } >> "$PACKAGER_ENV"
```

- A step's own `env` wins over these variables, and they win over the workflow's `env`.
- They do not reach other workflows or other matrix combinations.
- Names starting with `PACKAGER_` are reserved. An invalid line fails the step.
- One variable can hold just under 128 KiB, and all variables of a workflow together 1 MiB.

## Secrets

`secrets` names environment variables that a workflow needs. The manifest never contains their values:

```yaml
workflows:
  publish:
    secrets: [REGISTRY_TOKEN]
    steps:
      - run: [sh, -c, './publish.sh --token "$REGISTRY_TOKEN"']
```

- The value comes from the environment variable, or from the [stored secret](configuration.md#secrets) of the project if the variable is unset or empty. Push hooks, timers, and runners find stored secrets too.
- Only workflows that declare a secret get its stored value.
- A missing or empty secret stops the run before the first step.
- Their values are replaced by `***` in step output, displayed commands, and errors. Longer lines of a multiline secret are masked individually too.
- Masking prevents accidents. It does not stop a step from printing a secret in another form, such as Base64, or from writing it to a file.
- Output passes through Packager to be masked, so programs may turn off colors and progress bars.

## Commit status

`--status` reports the result to GitHub or GitLab as the commit status `packager/WORKFLOW`:

```sh
packager run test --clean --status
```

- It needs `--clean` or `--revision`, because a status describes a commit and not a working tree.
- The repository comes from the push URL of the project's remote. It must be on github.com, on a GitHub host that `gh` is signed in to, or on gitlab.com. The commit must already be there.
- Statuses are set through the GitHub CLI `gh` or the GitLab CLI `glab`, which must be installed and signed in with write access to the repository.
- GitLab shows the status as a job. If the commit has no pipeline, GitLab creates one for it.
- Tangled is not supported, because it documents no way to set a status from outside its own CI.
- The status contains the result and the duration, never output or error messages.
- If the status cannot be set, the run fails.

## Containers

`--container IMAGE` runs every step in a container instead of directly on your machine. It needs [Podman](https://podman.io), run as a normal user:

```sh
packager run test --clean --container docker.io/library/debian:stable-slim
packager runner install test --container docker.io/library/debian:stable-slim
```

- `packager run` and `packager timer install` require `--clean` or `--revision` with it. Push hooks and runners always test a commit.
- Steps see the checkout and the image, not your home directory or the repository. `.git` is read-only, and git commands on the project do not work in steps.
- Every step gets a new container. Only the checkout and the variables written to `PACKAGER_ENV` carry over, so the image must contain the tools.
- Steps get the variables of the workflow and its declared secrets, and nothing else from your environment.
- Steps are root in the container, which is your user outside of it. Do not run Packager itself as root: root in the container is then root on your machine.
- Steps can use the network.
- A missing image is pulled. An existing one is never updated; run `podman pull IMAGE` for that.
- A step that starts with `packager` uses the running Packager. The image must contain the libraries it needs in a recent enough version, such as a glibc at least as new as the one Packager was built with.
