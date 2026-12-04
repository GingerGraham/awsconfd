<!--
  Preface for GitHub Copilot: this file is a maintained copy of AGENTS.md at
  the repository root, which is the canonical version. Paths below are
  relative to the repository root, not to .github/. If the two differ,
  AGENTS.md is right.
-->

# Agent instructions — awsconfd

This is the canonical, tool-agnostic entry point for AI coding agents in
this repo. Claude Code reads it through `CLAUDE.md`; GitHub Copilot reads
`.github/copilot-instructions.md`, a maintained copy. Keep this file short.

## What this repo is

`awsconfd` is a single-file bash tool that manages `~/.aws/config` as a
directory of numbered fragments. It has two audiences, in priority order:

1. **Standalone users** — `install.sh`, no workbench. The primary product.
2. **workbench users** — workbench (`wb`, GingerGraham/workbench-core) tracks
   this repo as an *independent tracked tool* and loads its integration from
   `workbench.yml` and `shell/`.

## Read first

- `README.md` and `docs/*.md` — what the tool does (user docs; each
  `docs/<topic>.md` is also shown by `wb module docs awsconfd <topic>`).
- `dev/workbench-patterns.md` — the workbench contract this repo relies on.
  **Read it before touching `workbench.yml`, `shell/`, `.github/workflows/`
  or release mechanics.** It's a dated snapshot; when you have network
  access, check it against the upstream docs it lists, and flag drift
  rather than silently following either side.
- `dev/initial-build-docs/` — design history, including the `set -e` hazard
  catalogue (review §A0). Read before large changes to `awsconfd`.
- `.claude/skills/conventional-commits/SKILL.md` — before any commit or PR.

## Non-negotiables

Flag back rather than reinterpreting any of these away:

- **Standalone first.** `awsconfd` and `install.sh` never require, source or
  call workbench. workbench material lives only in `workbench.yml`, `shell/`,
  `docs/workbench.md` and `dev/workbench-patterns.md`. The one exception:
  `_managed_by_workbench` may make `self-update`/`uninstall` tell the user to
  use `wb` for a workbench-managed copy.
- **Bash 3.2, POSIX userland, no dependencies.** Forbidden in `awsconfd` and
  `install.sh`: `declare -A`, `mapfile`, `readarray`, `local -n`, `sed -i`,
  `readlink -f`, `realpath`, `stat -c`, `stat -f`, `grep -P`, `sort -V`,
  `${x,,}`, `${x^^}`, `jq`, `yq` (enforced by `tests/run-tests.sh`).
- **The AWS CLI is optional.** Any use of `aws` needs a built-in fallback
  that gives the same result (for key writes, byte-identical fragments).
  Tests use `tests/fake-aws`, never the runner's own `aws`.
- **`--dry-run` writes nothing**, in every command: preview, or refuse with
  exit 2. Never a silent no-op.
- **Prompts** go through `_prompt_user`/`_confirm`, read `/dev/tty`, and
  check `_have_tty` first; no terminal means the default or a refusal,
  never a crash.
- **`awsconfd.sha256` matches `awsconfd` in every commit** (`make hash`;
  pre-commit hook; `tests/check-checksum.sh` in CI).
- **Never bump `VERSION` by hand.** `release-stamp.yml` sets it on the
  release branch; Conventional Commits decide the version.
- **workbench integration rules** (detail in `dev/workbench-patterns.md`):
  no `deploy:` to denylisted paths (`~/.local/bin/` is one); no `hooks:`
  that write outside the module; files under `shell/` start silently in bash
  and zsh; keep `core_api` at the floor of what you use; paths you compute
  keep going through `<module>/current`, never `pwd -P`.
- **Conventional Commits on every commit and PR title** (squash merges);
  `CHANGELOG.md` `[Unreleased]` entry for anything user-facing.
- **No Windows/PowerShell.**
