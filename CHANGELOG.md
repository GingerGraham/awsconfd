# Changelog

All notable changes to awsconfd are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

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
