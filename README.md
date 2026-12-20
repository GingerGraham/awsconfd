# awsconfd - AWS CLI config.d fragment manager

AWS CLI has no native `include` or `config.d` support
([aws-cli#9036](https://github.com/aws/aws-cli/issues/9036), open since
2022). `~/.aws/config` has to be a single file.

`awsconfd` gives that file a `config.d`-style source of truth: a directory
of numbered INI fragments that get concatenated, validated, and installed
as `~/.aws/config`, with an optional file watcher that rebuilds on change.

It is meant to work across the common AWS CLI authentication paths, not just
Identity Center: SSO profiles, assume-role chains, static credentials that
live in `~/.aws/credentials`, and `credential_process`-backed profiles.

If you are deciding between auth methods, see
[`docs/auth-paths.md`](docs/auth-paths.md).

It solves three problems:

1. **Separation.** Organisation-level SSO configuration lives apart from
   per-identity, per-role profile configuration.
2. **Scale.** Managing twenty client organisations means giving each its
   own file(s) under a numbering scheme you define, not one file with
   twenty merge conflicts.
3. **Safety.** The generated file is marked as generated; fragments are
   never silently rewritten; hand-added fragments are tolerated as
   first-class input, not something the tool fights you over.

No dependencies beyond a POSIX userland, bash 3.2+, and `curl`/`wget` +
`sha256sum`/`shasum` at install time. Runs on Fedora/RHEL, Ubuntu/Debian,
openSUSE, Arch, macOS, and WSL2 (systemd assumed).

## Install

```bash
curl -fsSL https://github.com/GingerGraham/awsconfd/raw/main/install.sh | bash
```

The script installs the **latest release**. It downloads `awsconfd` and
`awsconfd.sha256` from that release, verifies the checksum (a missing checksum
is an error), and leaves it at `~/.local/bin/awsconfd`. Your `PATH`
isn't touched without `--modify-path`. Read it before running it - that's
the whole point of `curl | bash` being inspectable at the URL above.

To have the installer add `~/.local/bin` to your `PATH` (appended to
`~/.bashrc`, or `~/.zshrc` if there's no `.bashrc`), pass the flag through
the pipe:

```bash
curl -fsSL https://github.com/GingerGraham/awsconfd/raw/main/install.sh | bash -s -- --modify-path
```

If `~/.local/bin` isn't on your `PATH` and you'd rather do it yourself:

```bash
export PATH="$PATH:$HOME/.local/bin"
```

To install a specific tag, or the development branch, pass `--ref` (or set
`AWSCONFD_REF`):

```bash
curl -fsSL https://github.com/GingerGraham/awsconfd/raw/main/install.sh | bash -s -- --ref main
```

Flags have environment-variable equivalents: `MODIFY_PATH=1` for
`--modify-path` and `AWSCONFD_REF` for `--ref`, plus `INSTALL_DIR` and `REPO`.
`BRANCH` is still honoured as an older spelling of `AWSCONFD_REF`.
`./install.sh --help` lists them.

Or from a clone:

```bash
git clone https://github.com/GingerGraham/awsconfd && cd awsconfd && ./install.sh --local
```

### Updating

```bash
awsconfd self-update --check   # exit 0: up to date; exit 4: an update is available
awsconfd self-update           # install the latest release
```

`self-update` downloads `awsconfd` and `awsconfd.sha256` from the latest
release, the same way `install.sh` does, and refuses to install a file whose
checksum doesn't match. It then replaces the running copy in one atomic
`mv`. It compares SHA-256 sums, not version numbers, to decide whether an
update is needed. The checksum catches a corrupt or cut-off download; it is
not a signature, because both files come from the same place.

- `--ref TAG` installs a given tag or branch, including an older one.
- `--dry-run` downloads and checks the release, prints what it would
  replace, and changes nothing.
- Without `--ref`, it never replaces a copy whose version is newer than the
  latest release, such as one installed with `--ref main`.
- It refuses a copy it shouldn't replace in place: a symlink (update the
  file it points to), a copy inside a git clone (`git pull`), or a directory
  you can't write to. It never runs `sudo`.
- A copy managed by workbench is updated with `wb update awsconfd`.

## Quick start

Pick the path that matches how you authenticate today. SSO-backed and
legacy-IAM-backed profiles can coexist in the same `config.d`.

### SSO path

```bash
awsconfd init
awsconfd add-sso personal --start-url https://d-1234567890.awsapps.com/start --sso-region eu-west-2
awsconfd add-profile personal-admin --sso-session personal --sso-account-id 111122223333 --sso-role-name AdministratorAccess --region eu-west-2
awsconfd watch --install

# verify
awsconfd list profiles
aws configure list-profiles
```

### Legacy IAM path

Assumes the source profile already exists in `~/.aws/credentials`, for
example as `[legacy-admin]`.

```bash
awsconfd init
awsconfd add-profile audit-role --type assume-role --role-arn arn:aws:iam::444455556666:role/SecurityAudit --source-profile legacy-admin --region eu-west-2 --file 500-audit-role.conf
awsconfd list profiles --with-credentials-file
aws configure list-profiles
```

`init` creates `~/.aws/config.d/`, imports any existing hand-written
`~/.aws/config` (backed up first, split into `990-imported.conf`, never
touched again unless you explicitly ask `awsconfd` to update a section in
it), and does a first build. `add-sso`/`add-profile` write or update one
`[section]` block at a time. Run with no flags on a terminal and they
prompt: through the AWS CLI's own wizards when it's installed (see
[Using native AWS CLI commands with awsconfd](#using-native-aws-cli-commands-with-awsconfd)),
or through awsconfd's prompts otherwise. Pass flags for scripted,
non-interactive use.

For a legacy IAM role chain rooted in `~/.aws/credentials`, use the same
`add-profile` entry point:

```bash
awsconfd add-profile audit-role \
  --type assume-role \
  --role-arn arn:aws:iam::444455556666:role/SecurityAudit \
  --source-profile legacy-admin \
  --region eu-west-2 \
  --file 500-audit-role.conf
```

`legacy-admin` may live only in `~/.aws/credentials`; `awsconfd` will
resolve it read-only for validation, but it will not import or rewrite that
file.

For external credential providers that implement the AWS CLI
`credential_process` contract, see
[`examples/credential-process.spec.ini`](examples/credential-process.spec.ini).

Any setting the wizards don't ask about can be added with `--set`, which is
repeatable and works on both `add-sso` and `add-profile`. A dotted key
writes a nested setting:

```bash
awsconfd add-profile personal-admin --file 200-personal-admin.conf --yes \
  --sso-session personal --sso-account-id 111122223333 \
  --sso-role-name AdministratorAccess --region eu-west-2 \
  --set endpoint_url=https://localhost:4566 \
  --set s3.max_concurrent_requests=20
```

Credential keys (`aws_access_key_id`, `aws_secret_access_key`,
`aws_session_token`, `aws_security_token`) are refused. awsconfd never
writes credentials.

### Which writer is used

When AWS CLI 2.34.22 or later is on `PATH`, `add-sso`, `add-profile` and
drift capture write each key with `aws configure set`, pointed at the
fragment. Without it, or with an older version, awsconfd uses its built-in
writer, a copy of the AWS CLI's own, so the fragment comes out the same
either way. `--verbose` says which one ran. Set `AWSCONFD_WRITER=builtin`
or `AWSCONFD_WRITER=aws` to force one.

The AWS CLI is never given your real credentials file, `AWS_PROFILE` or
`AWS_DEFAULT_PROFILE`. If it fails, awsconfd stops and changes nothing.
On an existing section, both writers replace a key where it stands and add
new keys after the last one, so comments and nested blocks are kept.
Profiles named `default`, names with spaces, and short names that the AWS
CLI treats specially (such as `p` or `in`) always use the built-in writer.

## Command quick reference

For full usage and flags at any time:

```bash
awsconfd --help
```

| Command                                 | What it does                                                       |
| --------------------------------------- | ------------------------------------------------------------------ |
| `init`                                  | Create `config.d`, import any existing config, and run first build |
| `add-sso [NAME]`                        | Add or update an `[sso-session ...]` block                         |
| `add-profile [NAME]`                    | Add or update a `[profile ...]` block                              |
| `apply --spec FILE \| - [--force-modern-layout]` | Generate fragments from a spec file (or stdin), then build |
| `migrate [--dry-run\|--check] [--yes]` | Convert managed legacy 2-digit layout to the modern 3-digit model |
| `build [--force]`                       | Assemble `~/.aws/config` from fragments, capturing edits made outside awsconfd first |
| `capture [--accept-removals] [--prefer live\|fragments] [--dry-run]` | Copy edits made outside awsconfd into fragments, then build |
| `status`                                | Show fragments, staleness, drift, and watcher state                |
| `doctor [--fix]`                        | Validate fragments; optionally repair auto-fixable issues          |
| `list SUBJECT`                          | List `profiles`, `sso-sessions`, or `fragments`                    |
| `list profiles --with-credentials-file` | Include read-only shared-credentials-file profiles for diagnostics |
| `enable FRAGMENT`                       | Re-enable a disabled fragment                                      |
| `disable FRAGMENT`                      | Exclude a fragment from builds                                     |
| `watch --install`                       | Install watcher integration (systemd or launchd)                   |
| `watch --status`                        | Show watcher status                                                |
| `watch --uninstall`                     | Remove watcher integration                                         |
| `hook bash \| zsh`                      | Print shell hook snippet for prompt-time stale checks              |
| `self-update [--check] [--ref TAG]`     | Replace this copy with the latest release (checksum-verified)      |
| `uninstall [--purge]`                   | Uninstall watcher; optionally restore backup/purge state           |

`--dry-run` shows what would change and writes nothing. It works with `build`,
`apply`, `migrate`, `enable`, `disable` and `self-update`. Commands that can't
preview (`init`, `add-sso`, `add-profile`, `watch`, `uninstall`, and
`doctor --fix`) refuse it with exit code 2 and change nothing.

## How it works

```
~/.aws/config.d/
├── 000-defaults.conf        # [default]
├── 010-sso.conf             # [sso-session ...] blocks
├── 200-personal-admin.conf  # [profile ...] blocks for personal session
└── 210-customer-a-audit.conf
         |
    awsconfd build
         |
~/.aws/config             # GENERATED. Do not edit by hand.
```

`build` discovers every `*.conf` fragment in `LC_ALL=C` filename order,
validates it (see [validation](#validation) below), and concatenates it
into `~/.aws/config` behind a banner that names where it came from and a
sha256 digest of the fragment contents. Running `build` twice with
unchanged fragments is a true no-op: byte-identical output, and the output
file's mtime isn't touched. `*.conf.disabled` files, dotfiles, and anything
that isn't `*.conf` are skipped - `enable`/`disable` toggle a fragment by
renaming it, then rebuild.

## Organising your config

This falls directly out of AWS's own data model:

| Belongs to the organisation | Belongs to the identity                              |
| --------------------------- | ---------------------------------------------------- |
| `[sso-session <name>]`      | `[profile <name>]`                                   |
| `sso_start_url`             | `sso_session` (a reference)                          |
| `sso_region`                | `sso_account_id`                                     |
| `sso_registration_scopes`   | `sso_role_name`, `region`, `output`, `role_arn`, ... |

One `sso-session` is shared by every profile for that org. Adding a new
role in an existing org touches only a profile fragment - never the
session, never anyone else's fragment.

Non-SSO profiles are first-class too. An assume-role profile can point at a
`source_profile` defined either in config.d or in `~/.aws/credentials`, or
it can use `credential_source` for environment- or metadata-backed
credentials. Static profiles and `credential_process` profiles are managed as
plain `[profile ...]` fragments alongside the SSO-backed ones.

When you need to debug profile discovery across both config.d and the shared
credentials file, run `awsconfd list profiles --with-credentials-file`.

That diagnostics view is intentionally not deduped. If the same profile name
exists in both config.d and `~/.aws/credentials`, both entries are shown so
the source of each profile is explicit.

### Numbering scheme

Fragment filenames now follow a modern three-digit managed convention,
while legacy two-digit trees remain readable during migration.
`~/.config/awsconfd/scheme.conf` is the source of truth for what each prefix
means (`awsconfd init` seeds `000 = defaults`, `010 = sso-sessions`,
`950 = captured` and `990-999 = imported`):

```ini
[scheme]
000     = defaults
010     = sso-sessions
200-209 = personal
210-219 = customer-a
220-229 = customer-b
950     = captured
990-999 = imported
```

Each new `sso-session` gets its own auto-allocated 10-prefix range, starting
at `200-209` and moving upward by tens. SSO-backed `add-profile` then places
profiles into the range owned by their `sso_session` automatically, so you no
longer have to pick a filename prefix for the common SSO path. By default
(`strict = false`), a fragment whose prefix falls outside every declared
range just gets a warning from `doctor`; with `--strict` (or `strict = true`)
that becomes blocking. Full details: [`docs/numbering.md`](docs/numbering.md).

## The watcher

```bash
awsconfd watch --install
```

Installs a systemd user path unit (Linux/WSL2) or a launchd agent (macOS)
that rebuilds `~/.aws/config` when `config.d` changes, plus a build at
login that repairs anything the watcher structurally can't see (machine was
off, `git pull` happened while logged out). On a host with neither -
containers, minimal servers, WSL without systemd - `watch --install` isn't
an error: it exits 0, installs nothing, and recommends the shell hook
instead:

```bash
eval "$(awsconfd hook bash)"   # or: hook zsh, in your .bashrc/.zshrc
```

This runs a zero-fork staleness check on every prompt and only ever calls
`awsconfd build --quiet` when something's actually stale. It's the only
layer that works everywhere, and the only one that closes a real gap on
macOS (`launchd`'s `WatchPaths` fires on directory-mtime changes -
create/delete/rename - but not always on an in-place append). Check
everything with `awsconfd status`. Full details:
[`docs/watcher.md`](docs/watcher.md).

## Spec files - reproducing a setup

```bash
awsconfd apply --spec examples/multi-customer.spec.ini
```

A spec file is a valid AWS config file plus two `awsconfd:`-namespaced
control sections (`[awsconfd:scheme]`, `[awsconfd:layout]`) that say which
fragment each section belongs in. Applying one is transactional - staged,
validated, and only committed if the result is clean - and never overwrites
an existing section unless you pass `--force`. Legacy explicit two-digit
layout entries are rejected in a modern three-digit-managed tree unless you
re-run with `--force-modern-layout`, which tells `awsconfd` to re-place the
sections according to the modern scheme instead. See
[`docs/spec-file.md`](docs/spec-file.md) and the worked examples in
[`examples/`](examples/).

## Migrating a legacy tree

If you already have a managed two-digit tree such as `00-defaults.conf`,
`10-sso.conf`, or `20-personal-admin.conf`, convert it in one pass with:

```bash
awsconfd migrate --dry-run
awsconfd migrate --yes
```

`migrate` renames managed fragments into the modern three-digit layout,
rewrites `scheme.conf`, creates a backup under `~/.config/awsconfd/`, and
leaves unmanaged oddities alone. It is intended for trees that were already
managed by `awsconfd`, not arbitrary hand-organised layouts.

## Validation

`awsconfd doctor` checks everything and reports it verbosely, with
`--fix` for the auto-fixable (trailing newlines, CRLF, file permissions).
`awsconfd build` runs the blocking rules only, silently, before assembling

- a violation prints every failure found and refuses to touch the output
  file. Full rule table: [`docs/validation.md`](docs/validation.md).
- `credential_process` profiles are validated structurally but never executed
  by `awsconfd`; see [`docs/validation.md`](docs/validation.md) and
  [`examples/credential-process.spec.ini`](examples/credential-process.spec.ini).

## Hand-edited fragments

Fully tolerated. `awsconfd` only ever rewrites a section you explicitly ask
it to update, via `add-sso`, `add-profile`, or `apply --spec`, and even
then only that one `[section]` block - every other byte of the fragment is
untouched. To temporarily disable a fragment without deleting it:

```bash
awsconfd disable 210-customer-a-audit
# ...
awsconfd enable 210-customer-a-audit
```

(Any of `210`, `210-customer-a-audit`, or `210-customer-a-audit.conf` works,
unless the shorthand is ambiguous with another fragment prefix, in which case
`awsconfd` now asks you to be explicit.)

## Using native AWS CLI commands with awsconfd

You don't have to go through awsconfd to change your config. Run any
native command as you normally would, such as `aws configure sso`,
`aws configure set`, `aws login` or `granted sso populate`. awsconfd
captures what it wrote into the fragments at the next build, shell
prompt (with the [hook](#the-watcher)) or watcher run. The next section
says where each edit goes.

`add-sso` and `add-profile` use the same native wizards when they can.
With no value flags, on a terminal, and with AWS CLI 2.34.22 or later on
`PATH`:

- `awsconfd add-sso` runs `aws configure sso-session`.
- `awsconfd add-profile [NAME]` runs `aws configure sso [--profile NAME]`.
  This wizard signs you in through the browser so it can list your
  accounts and roles. The AWS CLI keeps that sign-in in its own cache, as
  `aws sso login` does; awsconfd never sees it.

The wizard works on a copy of your built config, so it offers the
sso-sessions you already have. When it finishes, awsconfd shows which
fragment each new or changed section will go to and asks before writing
(`--yes` skips the question). If you cancel the wizard or it fails,
nothing is changed.

awsconfd's own prompts run instead when you pass `--builtin`, set
`AWSCONFD_WRITER=builtin`, give any value flag (`--start-url`,
`--sso-account-id`, `--file`, `--set` and the like), use
`add-profile --type assume-role|static|process`, or the AWS CLI is
missing or older than 2.34.22. With no terminal, nothing prompts: the
command stops with exit code 2 and names the flags to pass.

## Edits made by the AWS CLI and other tools

`aws configure set`, `aws configure sso`, `aws login` and Granted write to
`~/.aws/config` directly. awsconfd keeps a copy of each build and compares
before it rebuilds. If the live file was changed since, that's **drift**.

By default the build **captures** it: new and changed keys go into the
fragment that holds their section, new sessions and SSO profiles go where
`add-sso` and `add-profile` would put them, and anything else goes to
`950-captured.conf`. Then it rebuilds, after backing the live file up as
`~/.aws/config.awsconfd-drift.N`. So you can use the native commands and
let awsconfd keep the fragments in step.

Removed keys or sections, and sections changed in both places, are never
applied by themselves: the build stops with exit code 5 and says which
`awsconfd capture` option applies them. Credential keys are never captured.
To discard the edits instead, run `awsconfd build --force`. Set
`drift = refuse` in `scheme.conf` to have every edit reported rather than
captured. Full details: [`docs/drift.md`](docs/drift.md).

## What it does **not** do

- **Credentials.** Never writes, imports, or backs up
  `~/.aws/credentials`, and never prompts for an access key or secret key.
  It may read that file, narrowly, to resolve `source_profile` names and to
  list the profile names in it (`list profiles --with-credentials-file`).
  Static-credential
  profiles still reference a name in that file; the file itself is entirely
  yours.
- **AWS CLI installation or `aws sso login`.** Out of scope - use the AWS
  CLI itself for those. `add-profile` may launch `aws configure sso`,
  which signs in as part of its wizard, but the AWS CLI does that and
  keeps the token; awsconfd never reads or stores it.
- **IAM policy, accounts, or Identity Center management.**
- **Encryption.** Fragments contain no secrets by design; if a
  `credential_process` command embeds one, that's on you (the fragment is
  mode `0600`, not encrypted).
- **Windows/PowerShell.** WSL2 is supported when systemd is present;
  without it, the shell hook (Layer 3) still works everywhere.

## Uninstall

```bash
awsconfd watch --uninstall     # removes the systemd/launchd units it wrote
rm ~/.local/bin/awsconfd       # awsconfd uninstall prints this; doesn't run it for you
```

## Troubleshooting

**Path unit not firing (systemd):** check
`systemctl --user status awsconfd-build.path`; headless hosts need
`loginctl enable-linger $USER` for the login-time build to have anything to
trigger on. Manual rebuild always works: `awsconfd build`.

**`awsconfd list profiles` and `aws configure list-profiles` disagree:**
run `awsconfd status --check` - if it reports stale, run `awsconfd build`
and check again. When AWS CLI v2 is on `PATH`, `build` has the CLI read
each new config before installing it, so a fresh build can't leave the two
disagreeing: see the next entry.

**A build stops with exit code 3 and "the AWS CLI could not read the new
config" or "reads a different set of profiles":** the AWS CLI checked the
config `build` was about to install and disagreed with it, so
`~/.aws/config` was left as it was. A different profile set is almost
certainly a bug in awsconfd's parser; please report it with the message.
To build anyway, run `awsconfd build --no-aws-check`, or set
`AWSCONFD_AWS_CHECK=off` for the watcher and the shell hook. The shell
hook prints one line for each rejected config, not a warning at every
prompt. See [`docs/validation.md`](docs/validation.md).

**`awsconfd list profiles --with-credentials-file` shows duplicate names:**
expected when the same profile exists in both config.d and
`~/.aws/credentials`. The diagnostics view intentionally preserves both
entries and does not dedupe.

**A build stops with exit code 5:** `~/.aws/config` was changed outside
awsconfd since the last build, and capture needs a decision (a removal or a
conflict), or `drift = refuse` is set. The message lists what changed, the
`awsconfd capture` option that applies it, and where the backup is. See
[`docs/drift.md`](docs/drift.md).

**A build refuses with a validation error:** the message names the
offending file, line, and rule (`docs/validation.md` has the fix for each).
The existing output file is never touched by a failed build.

## Using awsconfd with workbench

If you use [workbench](https://github.com/GingerGraham/workbench-core), you
can track awsconfd as a module and get the shell function, prompt hook, tab
completion and `wb tools install awsconfd` without editing your rc files:

```bash
wb add awsconfd https://github.com/GingerGraham/awsconfd.git
```

This is optional; the install above is complete on its own. See
[`docs/workbench.md`](docs/workbench.md) for moving from a standalone install
and for removal. Run `awsconfd watch --uninstall` before `wb remove awsconfd`.

## Contributing / running the tests

```bash
make dev-setup
make test
```

Plain bash, no framework, no external dependencies. Every test runs against
a throwaway `HOME`/`XDG_CONFIG_HOME`, never your real `~/.aws`.

`setup-pre-commit.sh` installs `pre-commit` if needed (via `pipx` when
available, otherwise `python3 -m pip --user`) and installs the repo's git
hook so ShellCheck runs before each commit.

`make dev-setup` is a convenience wrapper around that script for onboarding.
It also installs a hook that checks `awsconfd.sha256` still matches
`awsconfd`. After editing `awsconfd`, run `make hash` to regenerate it and
commit both files together; `tests/check-checksum.sh` fails CI if they drift.

## See also

- [AWS CLI config file docs](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-files.html)
- [`docs/spec-file.md`](docs/spec-file.md) - the `apply --spec` format in full
- [`docs/numbering.md`](docs/numbering.md) - the scheme manifest
- [`docs/watcher.md`](docs/watcher.md) - all four watcher layers
- [`docs/validation.md`](docs/validation.md) - every rule and its fix
- [`docs/drift.md`](docs/drift.md) - edits made outside awsconfd
- [`docs/workbench.md`](docs/workbench.md) - using awsconfd as a workbench module

## License

MIT
