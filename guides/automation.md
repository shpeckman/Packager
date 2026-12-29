# Run workflows automatically

## Push hook

`packager hook install` runs a workflow before every `git push` from this repository:

```sh
packager hook install test --jobs 4 --status
```

- The newest commit of each pushed branch or tag is tested in a clean checkout, not every commit in between. A failed workflow stops the push. Deleted branches and tags are skipped.
- With `--status`, a background process waits up to about ten minutes for the commits to appear on GitHub or GitLab and then marks the tested ones as passed. Problems are logged to `packager-status.log` in the Git directory. A stopped push sends no status, because the server does not have the commit.
- The hook stores the path of the `packager` executable and the given options. Run the command again to change them. `packager hook uninstall` removes the hook, `packager hook show` tells what is installed, `packager hook show --pre-commit` does so for the pre-commit hook.
- `packager hook install --pre-commit` runs [your own commands](configuration.md#pre-commit-commands) before each commit.
- Installing and uninstalling leave a `pre-push` hook alone that Packager did not install or that was changed since. Hook directories shared through the global or system Git configuration are refused.
- `git push --no-verify` skips the hook, so it does not replace checks that the server enforces.

### Push rules

`pushes` in the manifest selects workflows by the pushed ref:

```yaml
pushes:
  - refs: [refs/heads/**, refs/tags/v*]
    workflows: [test]
  - refs: [refs/tags/v*]
    workflows: [publish]
    phase: after
```

```sh
packager hook install --rules
```

- `refs` are patterns for full ref names. `*` does not match a slash, `**` does.
- `paths`, such as `[packages/core/**, shard.lock]`, runs the rule only when the push changes a matching file. The patterns are relative to the top of the repository, and a moved file counts with both paths. The changes of a new branch or tag are unknown, so its rules always run.
- `workflows` run in the listed order, each in a clean checkout of the pushed commit.
- `phase: before`, the default, runs them before the push and stops it on failure. `phase: after` runs them in the background once the ref has reached the remote. Their output goes to `packager-push.log` in the Git directory.
- After-push workflows are not run when the ref does not reach the remote within ten minutes.
- The rules are read from the manifest of each pushed commit. Deleted refs and commits without a manifest run nothing.
- Steps read the full ref name from `PACKAGER_REF`. A commit pushed under two matching refs runs the workflow once for each.
- `--input NAME=VALUE` reaches the workflows that declare the input.

## Timers

`packager timer install` runs a workflow on a schedule, with a systemd user timer:

```sh
packager timer install test --schedule daily
packager timer install test path/to/project --schedule 'Mon..Fri 09:00' --clean --status
packager timer list
packager timer uninstall test path/to/project
```

- `--schedule` takes a systemd calendar expression. `systemd-analyze calendar 'Mon..Fri 09:00'` shows when one runs next. Runs may start up to a minute late.
- `--input`, `--config`, `--clean`, `--revision`, `--jobs`, `--container`, and `--status` work as in `packager run`. Without `--clean` or `--revision` the workflow runs in the project directory as it is at that time.
- Each workflow of a project has at most one timer. Installing it again replaces the schedule and the options.
- A run that was missed while the computer was off is caught up once. A run that is due while the previous one is still going starts when that one ends.
- Steps get the `PATH` of the shell that installed the timer, but no other variables of that shell. Install the timer again after moving `packager` or changing `PATH`.
- The timer belongs to the path of the project. Before or after moving a project, run `packager timer uninstall` with the old path, then install the timer for the new one. Stored secrets belong to the path too, so store them again. `packager timer list` points out timers whose project is missing.
- Store the secrets that the workflow declares with [`packager secret set`](configuration.md#secrets). They are read at every run and never written to a unit file.
- `journalctl --user -u UNIT.service` shows the output.
- User timers run only while you are logged in, unless you enable lingering with `loginctl enable-linger`.
- Unit files that were changed after their installation are neither replaced nor removed.

## Runner

A runner tests every new commit on the branches of a remote, wherever it was pushed from. It is a systemd user service that asks the remote for new commits, so it needs neither an open port nor a webhook:

```sh
packager runner install test --branch main --status
packager runner list
packager runner uninstall test
```

- `--branch` can be given more than once. Without it, the runner watches the default branch of the remote. `--remote` names the remote, `origin` by default.
- `--interval SECONDS` sets how often the runner asks, 60 by default and at least 10. While the remote cannot be reached, it asks less often, at most five minutes apart.
- Each run uses a clean checkout of the commit, as `--revision` does. Your branches and working tree stay as they are.
- When several commits arrive between two checks, only the newest one of each branch is tested. A commit that failed is not tested again, a run that was interrupted is.
- `--status` sets the result as a commit status on GitHub or gitlab.com. `--input`, `--jobs`, `--config`, and `--container` work as in `packager run`.
- Steps run with your permissions, unless [`--container`](workflows.md#containers) isolates them. Watch only branches that people you trust can push to. Pull requests from forks are never tested.
- There is at most one runner per workflow and project. Installing it again replaces it. Reinstall it after moving the project.
- The service uses the `PATH` of the shell that installed it. Store the secrets that the workflow declares with [`packager secret set`](configuration.md#secrets). Every commit on a watched branch can use them.
- `journalctl --user -u UNIT.service` shows the output. `packager runner list` shows the unit and the last result of each branch.
- User services stop when you log out, unless you run `loginctl enable-linger`.
- This is not a GitHub Actions runner: it runs the workflows of `packager.json`, not those in `.github/workflows`.
