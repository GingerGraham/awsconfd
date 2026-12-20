# Changelog

All notable changes to awsconfd are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.8.0] - 2026-12-20

### Added

- `self-update` replaces the running copy with the latest GitHub release.
  It downloads `awsconfd` and `awsconfd.sha256` from the release tag,
  refuses a missing or mismatched checksum, and swaps the file in with one
  atomic `mv`. `--check` reports whether an update exists (exit 4 if so),
  `--ref TAG` installs a given tag or branch, and `--dry-run` downloads and
  checks the release but changes nothing. Without `--ref` it never replaces
  a copy newer than the latest release. It refuses symlinks, copies in a
  git clone and directories you can't write to, and points a
  workbench-managed copy at `wb update awsconfd`. `AWSCONFD_REPO` sets the
  repository it downloads from.

## [0.7.0] - 2026-12-16

### Added

- `doctor` warns (W8) about a profile that has `login_session`, as
  written by `aws login`, and also `sso_session`, `role_arn` or
  `credential_process`. AWS doesn't document which one the CLI uses.
- `build --no-aws-check` and `AWSCONFD_AWS_CHECK=auto|off` turn off the
  AWS CLI check below.

### Changed

- When AWS CLI v2 is on `PATH`, `build` now has it read the new config
  with `aws configure list-profiles` before installing it. If the CLI
  can't parse the file, or lists different profiles than awsconfd parsed
  from the fragments, the build stops with exit 3 and `~/.aws/config` is
  left as it was. This was a warning printed after the file was
  installed. The CLI is given an empty credentials file, so only the
  generated config is checked. Without the AWS CLI, or with v1, nothing
  changes.

## [0.6.0] - 2026-12-16

### Added

- `add-sso` and `add-profile`, run on a terminal with no value flags, now
  use the AWS CLI's own wizards when AWS CLI 2.34.22 or later is on `PATH`:
  `aws configure sso-session` and `aws configure sso [--profile NAME]`.
  The wizard edits a copy of the built config, so it offers your existing
  sso-sessions. awsconfd then shows which fragment each section goes to,
  asks, and files it the same way drift capture does. A cancelled or
  failed wizard changes nothing.
- `--builtin` on `add-sso` and `add-profile` keeps awsconfd's own prompts.
  `AWSCONFD_WRITER=builtin` does the same, and so does any value flag.
  `add-profile --type assume-role|static|process` always uses them.

### Changed

- With no terminal, `add-sso` and `add-profile` now name the flags to
  pass instead of a general "re-run with explicit flags".
- A new `[sso-session]` captured from `~/.aws/config` now gets its own
  profile range in `scheme.conf`, as `add-sso` gives it.

## [0.5.0] - 2026-12-04

### Added

- `add-sso` and `add-profile` take a repeatable `--set KEY=VALUE` for any
  setting the wizards don't ask about, such as `credential_cache`,
  `login_session` or `endpoint_url`. A dotted key writes a nested setting
  (`--set s3.max_concurrent_requests=20`). Credential keys are refused.
- `AWSCONFD_WRITER` (`auto`, `aws` or `builtin`) picks how keys are
  written. `--verbose` says which writer ran.

### Changed

- When AWS CLI 2.34.22 or later is on `PATH`, `add-sso`, `add-profile` and
  drift capture write keys with `aws configure set` against the fragment.
  Without it, awsconfd's built-in writer, a copy of the AWS CLI's own,
  produces the same fragment. The CLI never sees your credentials file or
  `AWS_PROFILE`, and if it fails nothing is changed.
- `add-sso` and `add-profile` now update an existing section in place, one
  key at a time, instead of rewriting it in a fixed key order. Comments and
  nested blocks such as `s3 =` inside the section are kept; before, the
  nested blocks were dropped.
- A key spelled with different capitals (`Region` for `region`) is renamed
  when it's updated, rather than duplicated.

## [0.4.0] - 2026-12-03

### Added

- Drift capture. When `~/.aws/config` was changed outside awsconfd
  (`aws configure set`, `aws configure sso`, `aws login`, Granted), `build`
  now copies the edits into the fragments and then rebuilds, instead of
  stopping. Changed and added keys go into the fragment that holds their
  section, new sessions and SSO profiles go where `add-sso` and
  `add-profile` would put them, and other new sections go to
  `950-captured.conf`. The live file is backed up as
  `config.awsconfd-drift.N` first. See `docs/drift.md`.
- `awsconfd capture [--accept-removals] [--prefer live|fragments] [--dry-run]`
  applies the edits capture never applies by itself: removed keys and
  sections, and sections changed both in `~/.aws/config` and in the
  fragments.
- A `drift` setting in `scheme.conf`: `capture` (the default), `refuse`
  (stop on drift, as in 0.3.1) or `overwrite` (back up and rebuild, as
  `build --force`).
- `init` seeds `drift = capture` and `950 = captured` in `scheme.conf`;
  `migrate` keeps the `drift` setting and renames `95-captured.conf` to
  `950-captured.conf`.
- The systemd path unit and the launchd agent also watch `~/.aws/config`,
  so a native edit is captured without waiting for a prompt. Run
  `awsconfd watch --install` again to update existing units; `watch --status`
  says when they need it.
- workbench: tab completion for `capture` and its options.

### Changed

- `build` exits 5 on drift only when capture needs a decision (a removal or
  a conflict), or with `drift = refuse`. Credential keys are never captured.
  Comment-only edits are backed up and not kept.
- With `drift = capture`, `add-sso`, `add-profile`, `apply`, `enable`,
  `disable` and `migrate` capture and rebuild first instead of refusing.
  They still refuse, changing nothing, when capture needs a decision.
- `status` shows the drift mode and what the next build will capture or is
  waiting on, and counts a live file edited after the last build as stale.

## [0.3.1] - 2026-12-02

### Added

- Drift detection. `build` keeps a copy of its output in
  `~/.config/awsconfd/last-build.conf`. When `~/.aws/config` was changed
  outside awsconfd since then (`aws configure`, `aws login`, Granted), the
  build backs it up as `config.awsconfd-drift.N`, lists the sections and keys
  that changed, and stops with the new exit code 5. `build --force` backs up
  and rebuilds. See `docs/drift.md`.
- `status` shows drift, and `status --check` and `doctor` exit 5 on drift.
- The shell hook prints a one-line warning, once per edit, when
  `~/.aws/config` was changed outside awsconfd.

- workbench integration. After `wb add awsconfd https://github.com/GingerGraham/awsconfd.git`
  you get an `awsconfd` shell function, the prompt-time rebuild hook, tab
  completion for subcommands, flags and fragment names, and
  `wb tools install awsconfd`. See `docs/workbench.md`. Standalone installs
  are unchanged.
- `install.sh` accepts `--local`, `--modify-path` and `--help`, as the README
  already described.
- `install.sh` installs the latest release by default. `--ref <ref>` or
  `AWSCONFD_REF` selects a tag or branch, for example `--ref main` for the
  development branch.

### Changed

- `install.sh` fails when the checksum cannot be downloaded for a remote
  install; it used to warn and carry on.
- `install.sh` appends the install directory to `PATH` instead of prepending
  it, and matches `PATH` entries exactly instead of by substring.
- `uninstall` on a copy managed by workbench says to use `wb remove awsconfd`.

### Fixed

- `build` overwrote edits that native AWS CLI commands made to
  `~/.aws/config` with no backup. It now stops and reports them.
- `add-sso`, `add-profile`, `apply`, `enable`, `disable` and `migrate` refuse
  with exit code 5, before changing any fragment, when `~/.aws/config` has
  drifted.

- `migrate --dry-run` performed a real migration. It now previews and writes
  nothing.
- `--dry-run` was silently ignored by `enable`, `disable` and every other
  command that writes. `enable` and `disable` now preview. `init`, `add-sso`,
  `add-profile`, `watch`, `self-update`, `uninstall` and `doctor --fix` refuse
  it with exit code 2 and change nothing.
- `migrate` gave two fragments in the same numbering range the same prefix. They
  now get consecutive prefixes (`200`, `201`, `202`).
- Prompts aborted with `response: unbound variable` when there was no
  controlling terminal (CI, cron, systemd, hooks). They now use the default, or
  refuse with exit code 2.
- `watch --install` from a workbench copy wrote a snapshot path that workbench
  deletes after three updates, so the watcher would stop working. The unit now
  goes through `<module>/current`.
