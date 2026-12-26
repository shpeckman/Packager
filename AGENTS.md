# AGENTS.md

Packager is a Crystal command-line program that builds Linux packages from `packager.json` or `packager.yml` and runs the workflows defined there. The [guides](guides/) describe its behavior.

## Layout

- `src/packager/cli/`: argument parsing, help text, `init`, the embedded skill
- `src/packager/manifest/`: manifest types, schema, semantic checks
- `src/packager/package/`: staging, ELF dependencies, archives, `.run` installer
- `src/packager/workflow/`: plans, runners, cache, matrix, secrets, containers, timers, runner service
- `src/packager/git/`: clean checkouts, push hook, commit status
- `src/packager/ci/`: GitHub and GitLab output
- `src/packager/system/`: commands, process trees, cancellation, systemd units
- `spec/`: specs, with shared helpers in `spec/spec_helper.cr`
- `plugin/`: agent plugin; `claude/` and `pi/` hold the code for each host, `shared/` what both use
- `plugin/skills/packager/SKILL.md`: agent skill, embedded in the binary at compile time
- `install.sh`: curl installer
- `guides/`: user documentation; `README.md` stays a short entry page

## Build and check

```sh
make build                                # bin/packager
crystal tool format --check src spec
make test                                 # all specs and the install.sh syntax check
crystal spec spec/timer_spec.cr           # one spec file
```

The full suite takes a few minutes. While working, run the spec files that cover the change; run everything before the work is merged.

After changes in `plugin/`, with Bun and Claude Code installed:

```sh
cd plugin
bun test pi/tests
claude plugin test .
bunx tsc -p .
```

## Code

- Idiomatic, compiler-friendly Crystal with attention to performance. Prefer data-driven design, and keep each fact in one place so that a change does not spread over many files.
- Raise `Packager::Error` for problems the user can fix, with a message that names the file, option or value.
- Run external programs with argument arrays, never through a shell string.
- Every process, temporary directory and checkout must be cleaned up when a run fails or is interrupted.
- Specs use fake programs and local repositories. They must not need the network or change the user's settings.

Doc comments are for `crystal docs`:

- The first sentence says what the feature does or returns, in the third person present ("Returns …").
- Add more only for contracts the caller cannot infer, or for a short example.
- Leave out implementation details, and comments on self-explanatory getters and predicates.
- Italicize parameters (`*name*`) and put references to features in backticks. Never reference private or `:nodoc:` features.

## Changes that belong together

- **Command or option:** help text in `src/packager/cli/cli.cr`, `guides/commands.md`, the guide for the topic, and `SKILL.md`
- **Manifest field:** types, schema and checks in `src/packager/manifest/`, `guides/manifest.md` or `guides/workflows.md`, and `SKILL.md`
- **`--json` output:** the types in `plugin/claude/types/` and the plugin tests
- **New guide:** the list in `README.md`

## Branches and releases

- `main` is the only long-lived branch. Work on a branch such as `feat/NAME` or `fix/NAME`, never directly on `main`.
- Branch commits are one lowercase imperative line of at most 50 characters, without a type prefix.
- A branch is merged with a merge commit that carries one Conventional Commits message. Only these messages count for the changelog.
- Do not edit version numbers or `CHANGELOG.md` by hand; the release step does that.
- Merge, push and release only when the maintainer asks.

## Traps

- `install.sh` is served from `main`, so a change is live as soon as it is pushed. It must keep working with the latest published release. The names of the release files must not change.
- Run `make build` before `bin/packager build`. An older binary writes its own, older `.run` installer.
- The version is read from `shard.yml` at compile time. Use the Makefile, which keeps a compiler cache per version.
- Timer and runner units carry a marker and a digest. Changing their format makes installed units look foreign.
