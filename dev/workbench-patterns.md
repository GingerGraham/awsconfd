# workbench patterns for awsconfd

A snapshot of the parts of the workbench contract this repo relies on, so
an agent can work on the integration without access to workbench's own
docs. **Snapshot of workbench-core v2.34.1, Core API 1.14, 2026-11-29.**

When you have network access, check it against the upstream sources:

- Manifest spec: https://github.com/GingerGraham/workbench-core/blob/main/contracts/manifest-spec.md
- Core API: https://github.com/GingerGraham/workbench-core/blob/main/contracts/core-api.md
- Module authoring guide: https://github.com/GingerGraham/workbench-core/blob/main/docs/guide/module-authoring.md
- Repo standards (CI, governance): https://github.com/GingerGraham/workbench-core/blob/main/docs/module-repo-standards.md
- Decisions log: https://github.com/GingerGraham/workbench-core/blob/main/docs/decisions-log.md

Where upstream and this file disagree, upstream wins: update this file in
the same PR and say so.

## 1. What workbench is, and where awsconfd fits

workbench is a modular shell-environment manager. `workbench-core` ships
the `wb` CLI, a shell loader, a sync engine and a Core API of shell
functions. Two kinds of repo plug into it, through the same contract:

- **Ecosystem modules** (`workbench-git`, `workbench-cloud`, …): meaningless
  without workbench.
- **Independent tracked tools** (awsconfd): fully usable alone; optionally
  ride along with workbench. Added by URL, not from workbench's catalog:
  `wb add awsconfd https://github.com/GingerGraham/awsconfd.git`.

## 2. How workbench fetches and lays out a module

- **Tracking.** Default mode `latest` = the highest tag shaped `X.Y.Z`, with
  an optional `v` (`v1.2.3`). `v1.2`, `v1.2.3.4` and `v1.2.3-rc1` are
  skipped. **No such tag means `wb add` fails in `latest` mode.** Other
  modes: `--branch <b>` (dev; uses git as transport), `--tag`, `--commit`.
- **Fetch.** Public repo + tag: GitHub API + tarball, **no git** at all.
- **On disk:**
  `~/.local/share/workbench/modules/<name>/{sync.conf, snapshots/<ref>-<sha>/, current -> snapshots/…}`.
  - Snapshots are **read-only** (`chmod -R a-w`); 3 are kept.
  - `current` flips on update.
  - `<name>` is the name the user chose.
- **Paths.** Registered files are read from `<module>/current/<src>`.
  Anything that records its own path (systemd `ExecStart=`, symlinks) must
  go through `current` — **never resolve with `pwd -P`**, or it breaks
  when old snapshots are pruned.
- **Unattended adoption.** Scheduled syncs adopt a new `latest` release
  only after it has been seen for 3 days (release cooldown); `wb update`
  adopts immediately.

## 3. The manifest

**Filename.** `workbench.yml` with `version: 2`. Discovery order:
`workbench.yml`, `workbench.yaml`, `wb.yml`, `wb.yaml`, `.dotfiles-sync.yml`.

- Only the first match is read; manifests never merge.
- Filename and version are a bound pair: the first four need `version: 2`;
  `.dotfiles-sync.yml` needs `version: 1`.
- Put comments about `version`/`branch`/`core_api` **on their own line**:
  older cores read an inline `# …` as part of the value.
- Unknown keys are ignored at sync time; the validator is stricter.

**Fields awsconfd uses:**

| Field | Meaning |
|---|---|
| `core_api: ">=X.Y <2.0"` | Required for `register:` to be honoured. Set the floor to the newest Core API feature you use (table in §5). If the host's core is older, it refuses the new register list and keeps the previous one. |
| `info.description` | One line, shown by `wb module info`. |
| `overrides_src: <file>` | Copied **once** to `~/.config/workbench/local/overrides/<name>.sh`, never touched again. Loaded before the module's shell files; the user's `settings.sh` still wins. For `${VAR:-default}`-style knobs. No `dest`. |
| `register.shell[]` | `{src, tier}`. Tiers, in load order: `env`, `core`, `tools`, `platform`, `distro`, `lazy`. Never a `dest` (rejected). |
| `register.installers[]` | `{src}`. Files whose `install-<name>` functions `wb tools` offers. |
| `register.getters[]` | `{name, function, label}`. Leave the function undefined: workbench generates it (Core API 1.8), listing function and alias names that start a line, excluding `_`-prefixed ones. |

**Docs.** No manifest field.

- `wb module docs <name>` prints `HELP.md`, or falls back to `README.md`.
- Each `docs/<topic>.md` is a topic: `wb module docs <name> <topic>`.
- Topic names are lowercase letters, digits and `-`. Subdirectories aren't topics.

**Fields awsconfd deliberately doesn't use:**

- **`deploy[]`** copies or links files to a `~/` destination. The denylist
  (case-insensitive; a directory is refused as itself and everything
  under it):
  - directories: `~/.ssh/`, `~/.gnupg/`, `~/.config/shell/`, `~/.config/git/`,
    `~/.config/dotfiles/`, `~/.config/workbench/`, `~/.config/external-sync/`,
    `~/.config/systemd/user/`, `~/Library/LaunchAgents/`, **`~/.local/bin/`**,
    `~/.local/share/workbench/` (except `modules/<own-name>/files/`),
    `~/.config/autostart/`, `~/.config/environment.d/`, `~/.bashrc.d/`
  - files: `~/.bashrc`, `~/.zshrc`, `~/.profile`, `~/.gitconfig`,
    `~/.bash_profile`, `~/.bash_login`, `~/.bash_logout`, `~/.zshenv`,
    `~/.zprofile`, `~/.zlogin`, `~/.zlogout`, `~/.bash_aliases`

  The sync engine enforces the denylist at runtime, not just the validator.
- **`hooks.post_deploy`** runs a script after each update, only on machines
  that opted in with `--allow-hooks`, with approval bound to a commit.
  Environment: `WORKBENCH_MODULE_NAME`, `WORKBENCH_MODULE_DIR`,
  `WORKBENCH_SYNC_REASON` (`add`|`track`|`manual`|`scheduled`). The working
  directory is the read-only snapshot. **A hook must never write outside
  the module's own directory.** Installing systemd/launchd units from a
  hook is therefore not allowed; that's why the watcher is user-run.
- **`layers`** add an include block to a user's own `~/.gitconfig`,
  `~/.ssh/config`, tmux.conf or vimrc. Not relevant to awsconfd.

## 4. Rules for files under `shell/`

These are checked by workbench's module CI (§6).

1. **bash and zsh.** Every `register.shell` file is sourced into both.
   In zsh:
   - an unquoted `$var` doesn't word-split;
   - arrays start at 1;
   - `shopt`, `read -a` and `compgen` don't exist;
   - `${BASH_SOURCE[0]}` is empty inside a function — compute paths at
     file top level as `${BASH_SOURCE[0]:-$0}`;
   - a glob that matches nothing is an error — use
     `setopt localoptions nullglob` in a zsh-only branch inside the
     function, or check first.
2. **bash 3.2**, as everywhere.
3. **Clean start.** Nothing on stderr when interactive bash or zsh starts,
   with a bare `PATH` and with a normal one. Guard optional tools with
   `command -v`.
4. **No `install-*` calls** from shell files. Installer files are never
   loaded into the user's shell; tell users to run `wb tools install <name>`.
5. **No bare `cd` or `ls`** in sourced code: a host alias (zoxide, eza)
   would be baked into the function. Use `builtin cd` / `command ls`, or
   parameter expansion for paths. A bare `cd` in a `$(…)` under zsh also
   fires the user's `chpwd` hooks.
6. **Availability checks.** A public function that needs an external tool
   declares a check, or CI fails: `_<name>-available` returning 0/1, or
   `_wb_declare_availability <command> <name>…`. Checks must be cheap
   (`command -v`, file tests; 1 s timeout). awsconfd's `awsconfd` function
   needs nothing external, so it declares none.
7. **Aliases.** Never a bare `alias`; use
   `workbench_alias_define <name> <module> <value>` (Core API 1.10). It
   refuses to replace a user's alias or function. awsconfd defines no aliases.
8. **Names.** Public functions start a line (the getter finds them that
   way). Helpers start with `_`.

## 5. Core API pieces awsconfd uses or may use

| Item | Since | Notes |
|---|---|---|
| `WORKBENCH_SHELL` | 1.0 | `bash` \| `zsh` \| `sh` |
| `WORKBENCH_OS` | 1.0 | `Linux` \| `Mac` |
| `WORKBENCH_WSL` | 1.0 | `true` \| `false` |
| Generated getters | 1.8 | See §3 |
| `workbench_alias_define` | 1.10 | See §4.7 |
| `workbench_complete <provider> <cmd>…` | 1.13 | Tab completion in bash and zsh. Core calls `<provider> <index> <cmd> <word1>…`; `<index>` is the position being completed (0 = the command). Print one candidate per line, optionally `candidate<TAB>description` (zsh shows it), or the single line `@files` for file-name completion. Runs on every TAB: fast, nothing on stderr. Guard the call with `command -v workbench_complete`. |
| `log_info` / `log_warn` / `log_error` | — | Available to installer functions (every workbench module's installers use them). |
| `_read_prompt` / `_wb_have_tty` | — | Core's `/dev/tty` prompt helpers. **awsconfd keeps its own equivalents** (`_prompt_user`, `_have_tty`) because it must run standalone. |

Core API 1.14 (current) adds Homebrew PATH activation; nothing awsconfd
needs.

## 6. Installers (`wb tools`)

- Every top-level `install-<name>` function in a `register.installers`
  file is offered as `<name>`. `wb tools install <name>` runs it;
  `wb tools upgrade` runs it only when `installed-<name>` returns 0.
- `installed-<name>`: **0 installed, 1 not installed**, anything else or
  undefined means "don't know". It must be correct and cheap; a wrong 0
  makes `upgrade` run the installer every time.
- No positional arguments; installers run in bash (`WORKBENCH_SHELL=bash`)
  in isolation, never in the user's shell, never during background sync.
- Reserved names: `all`, `list`, `install`, `upgrade`, `status`.
- `~/.local/bin` is on PATH **at the end** (workbench appends it), and it's
  where `wb tools` installers put user binaries. Never overwrite a file
  there that isn't yours.

## 7. CI and releases (shared workflows in workbench-core)

Thin callers in `.github/workflows/`, pinned to a core release tag
(Dependabot bumps the group):

- `ci.yml` → `module-ci.yml` with `module_name`.
- `pr-check.yml` → `module-pr-check.yml`.
- `release.yml` → `module-release.yml`.
- `release-finalize.yml` → `module-release-finalize.yml`.

**`module-ci.yml` jobs:**

1. shellcheck over `shell/**/*.sh` and `hooks/*.sh` (all severities).
2. The manifest validator. A repo with no manifest at all fails it
   (`no manifest found`); it is not treated as fetch-only. Observed on
   awsconfd PR #1, 2026-11-30.
3. Every `tests/check-*.sh`, run with `bash` on Ubuntu and macOS.
4. "Add to core", on Ubuntu and macOS, in a scratch HOME:
   - real `wb add <name> <repo-url> --allow-hooks`,
     `wb track --branch <PR branch>`, `wb update`;
   - checks every `deploy:` dest landed, every getter appears in
     `wb functions`, every installer appears in `wb tools list`;
   - a second `wb update` changes nothing;
   - `wb remove` is clean.
   An optional `tests/check-add-to-core.sh` runs afterwards with `WB`,
   `MODULE_NAME`, `MODULE_URL`, `MODULE_BRANCH`, `MODULE_ROOT` set.
5. Clean shell start, bash and zsh, bare and normal PATH: no stderr, and
   every getter exits 0 and lists at least one of the module's names.
6. gitleaks, ClamAV and a dangerous-shell-pattern scan.

By default it tests against core's latest release; dispatch with `core_ref`
to test against an unreleased core change.

**Release pipeline:**

1. On a push to `main`, compute the bump from Conventional Commits since
   the last `vX.Y.Z` tag. A manual dispatch can raise the floor
   (`bump_type`), never lower it.
2. Branch `release/vX.Y.Z`; commit the rewritten `CHANGELOG.md`
   (`[Unreleased]` → `[X.Y.Z] - date`; **refuses if `[Unreleased]` is
   empty**) via the API with the `workbench-core-release-bot` App token
   (repo var `RELEASE_APP_ID`, secret `RELEASE_APP_PRIVATE_KEY`); open
   `chore(release): vX.Y.Z` with **auto-merge (squash)** on.
3. On merge, finalize tags the merge commit and publishes a GitHub Release.

It edits no other file. awsconfd's own `release-stamp.yml` sets
`readonly VERSION="X.Y.Z"` and the checksum on the release branch, and is
a required check so auto-merge waits for it.

## 8. Patterns workbench learned that apply to awsconfd standalone too

- **Is there a terminal?** `{ : </dev/tty; } 2>/dev/null`, not
  `[[ -r /dev/tty ]]` (true without a controlling terminal).
- **PATH:** append user-writable directories, never prepend.
- **Dry runs** are a promise: preview or refuse, never a silent no-op.
- **Never overwrite or delete what you didn't create**; when you replace
  something, back it up and say where.
- **Removal leaves notes:** say what's left behind and how to remove it
  (for awsconfd: watcher units before `wb remove`).
- **Global flags parsed ahead of the command** must be honoured by every
  command (the `migrate --dry-run` bug).

## 9. Known gap

workbench has no sanctioned way for a module to install a user service
(systemd user unit / launchd agent). A core feature, a `services:`
manifest key with engine-computed unit paths, is being designed. Until it
ships and awsconfd adopts it in a deliberate follow-up, the watcher stays
`awsconfd watch --install`, run by the user.
