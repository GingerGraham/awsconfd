# Contributing to awsconfd

Thanks for helping. This is a small, single-file tool maintained by one
person, so please keep changes focused.

## The one rule

**Standalone first.** awsconfd is installed with `install.sh`, and most users
have never heard of workbench. `awsconfd` and `install.sh` must keep working
with no workbench installed, and must never require, source or call it. The
only workbench-specific material lives in `workbench.yml`, `shell/`,
`docs/workbench.md` and `dev/workbench-patterns.md`.

## Development setup

```bash
make dev-setup   # installs pre-commit hooks: shellcheck, and a check that awsconfd.sha256 matches
make test        # runs tests/run-tests.sh
make hash        # regenerates awsconfd.sha256 after you edit awsconfd
```

Commit `awsconfd` and `awsconfd.sha256` together. `tests/check-checksum.sh`
fails CI when they differ. Tests run against a throwaway `HOME`, never your
real `~/.aws`.

Tests never need the AWS CLI. Anything that calls `aws` uses
`tests/fake-aws`, which reproduces the real CLI's config edits; see
`dev/aws-cli-offload-notes.md`. To check a newly released CLI against the
recorded behaviour, run `AWSCONFD_TEST_REAL_AWS=1 make test` with it on
`PATH`.

## Commits and pull requests

Every commit and every PR title is a [Conventional Commit](https://www.conventionalcommits.org/):
`type[(scope)][!]: subject`. PRs are squash-merged, so the PR title becomes
the commit on `main` and decides the release.

| Type | Release |
| --- | --- |
| `feat` | minor |
| `fix`, `perf` | patch |
| `docs`, `test`, `chore`, `ci`, `build`, `refactor` | none |
| any type with `!`, or a `BREAKING CHANGE:` footer | major |

Don't edit `VERSION` in `awsconfd` by hand. The release workflow stamps it.

## Changelog

If a change is visible to users, add a line under `## [Unreleased]` in
`CHANGELOG.md` (`Added`, `Changed`, `Fixed`). The release pipeline refuses to
cut a release while `[Unreleased]` is empty, and renames it to the version
when it releases.

## Shell constraints

`awsconfd` and `install.sh` run on bash 3.2 (the macOS `/bin/bash`) and only
a POSIX userland. These are forbidden, and `tests/run-tests.sh` enforces
them: `declare -A`, `mapfile`, `readarray`, `local -n`, `sed -i`,
`readlink -f`, `realpath`, `stat -c`, `stat -f`, `grep -P`, `sort -V`,
`${x,,}`, `${x^^}`, `jq`, `yq`.

The script runs under `set -euo pipefail`, so also avoid `((x++))`, ending a
function with `[[ cond ]] && cmd`, and assigning inside `( ... )` and
expecting the value back. `dev/initial-build-docs/awsconfd-review-and-phase2.md`
(section A0) explains why.

`--dry-run` writes nothing: a command previews, or refuses with exit 2.
Prompts go through `_prompt_user` and `_confirm` and check `_have_tty` first.

No Windows or PowerShell support.

## Working on the workbench integration

Read `dev/workbench-patterns.md` first. It records the parts of workbench's
contract this repo relies on. To test a change end to end, add your fork and
follow your branch:

```bash
wb add awsconfd https://github.com/<you>/awsconfd.git
wb track awsconfd --branch <your-branch>
```

Pull requests run workbench's shared module CI: shellcheck, the manifest
validator, every `tests/check-*.sh` on Ubuntu and macOS, a real `wb add`
round trip, and secret, malware and dangerous-pattern scans. A pull request
that changes only documentation, and every run on `main`, runs Ubuntu only.
