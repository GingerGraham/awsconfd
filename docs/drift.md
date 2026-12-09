# Drift: edits made outside awsconfd

Native commands write to `~/.aws/config` directly. `aws configure set`,
`aws configure sso`, `aws login` and Granted all do this. Their edits are
not in any fragment, so a rebuild would replace them.

awsconfd calls this **drift**. By default it copies the edits into the
fragments, then rebuilds. This is **capture**.

## How it is detected

After every successful build, awsconfd saves a copy of the output to
`~/.config/awsconfd/last-build.conf` (mode `0600`). Before the next build
writes anything, it compares the live file with that copy. Any difference
is drift, including a change to a comment.

Only a file that carries the awsconfd banner can drift. A file without the
banner is hand-written or foreign: the first build backs it up as
`config.awsconfd-backup.N` and replaces it, as before.

The snapshot records which config file it was taken for. A build for a
different `--config-file` doesn't compare against it.

## Choosing what build does: the `drift` setting

Set it in the `[awsconfd]` section of `~/.config/awsconfd/scheme.conf`:

```ini
[awsconfd]
version = 1
strict  = false
drift   = capture
```

| Value | On drift, `build`... |
|---|---|
| `capture` (default) | Copies the edits into fragments, then rebuilds. Removals and conflicts stop it (exit 5) |
| `refuse` | Backs up the live file, reports the edits, and stops (exit 5) |
| `overwrite` | Backs up the live file and rebuilds without the edits, as `build --force` |

With no `scheme.conf`, or no `drift` line, the mode is `capture`. An
unknown value warns and counts as `capture`.

`build --force` always overwrites, whatever the setting.

## How capture works

Capture compares three versions of each section, key by key: the last build,
the live file, and a fresh build of the current fragments.

| Change in the live file since the last build | What capture does |
|---|---|
| New section | Writes it to a fragment (see "Where new sections go") |
| Changed or added key in an existing section | Writes the key into the fragment that holds the section |
| Removed key or section | Stops. `awsconfd capture --accept-removals` applies it |
| Section also changed in the fragments since the last build | Conflict: stops. `awsconfd capture --prefer live` or `--prefer fragments` resolves it |
| Credential key (`aws_access_key_id`, `aws_secret_access_key`, `aws_session_token`, `aws_security_token`) | Never captured; reported |
| Comment, blank line or whitespace | Ignored |
| A key above the first section | Never captured; reported |

A changed key is replaced where it stands in its fragment. An added key goes
after the section's last key line, before trailing blank and comment lines.
Plain `key = value` changes are written with `aws configure set` when AWS
CLI 2.34.22 or later is on `PATH`, and by awsconfd's built-in copy of the
same writer otherwise. A key with nested settings (an `s3 =` block and the
indented lines under it) is copied by awsconfd as one unit, because
`aws configure set` can't remove a nested setting that was deleted. If a key
and its fragment already hold the same value, there's nothing to do; the
same change made in both places is not a conflict.

Capture is **all or nothing**. If anything in the drift is a removal or a
conflict, nothing is captured, not even the parts that could be. The report
lists everything that needs a decision.

Capture works on a staged copy of `config.d` and `scheme.conf`, validates
the result with the same rules as `build`, and only then copies the changed
files back. If the captured result fails validation, nothing is changed and
the build exits 3.

After a capture, the build backs up the live file as
`~/.aws/config.awsconfd-drift.N`, then rebuilds it from the fragments. The
backup keeps anything capture ignored: comments, credential keys, and the
original layout.

### Where new sections go

New sections are placed by the same rules as `add-sso`, `add-profile` and
`apply`:

| Section | Fragment |
|---|---|
| `[default]` | The `defaults` fragment (`000-defaults.conf`) |
| `[sso-session x]` | The `sso-sessions` fragment (`010-sso.conf`). In a 3-digit tree, `x` also gets a profile range in `scheme.conf` if it doesn't have one |
| `[profile x]` with `sso_session = s`, in a 3-digit tree | A new fragment at the next free prefix in the range owned by `s`. The range is added to `scheme.conf` if `s` doesn't have one yet |
| Anything else | `950-captured.conf` |

`950-captured.conf` is the named home for captured sections that have no
other place. `init` seeds `950 = captured` in `scheme.conf`. On an older
`scheme.conf`, capture adds the line the first time it uses the file. In a
legacy 2-digit tree the file is `95-captured.conf`, and `migrate` renames
it to `950-captured.conf`. Move sections out of it whenever you like.

## Example

`aws login` added `login_session` to a profile, and `aws configure sso`
appended a session and a profile:

```
$ awsconfd build
INFO: captured edits made outside awsconfd into ~/.aws/config.d:
  captured key:    [profile dev] login_session -> 200-dev.conf
  captured section: [sso-session corp] -> 010-sso.conf
  captured section: [profile corp-admin] -> 210-corp-admin.conf
  scheme.conf:     added 210-219 = corp
INFO: the previous file is backed up at ~/.aws/config.awsconfd-drift.1
OK: config built: ~/.aws/config
```

A removed key stops it:

```
$ awsconfd build
ERROR: ~/.aws/config was changed outside awsconfd since the last build, and some of it needs a decision:
  key removed:     [profile dev] output  (apply with: awsconfd capture --accept-removals)
  Nothing was captured. To discard the edits instead, run 'awsconfd build --force'. It backs up ~/.aws/config first.
ERROR: build: not rebuilt; the current file is backed up at ~/.aws/config.awsconfd-drift.1
```

Values are never printed, so a secret placed in the file by mistake
doesn't reach a terminal or log.

## The capture command

```
awsconfd capture [--accept-removals] [--prefer live|fragments] [--dry-run]
```

Runs capture, then builds. It works in every drift mode, so with
`drift = refuse` it is how you keep the edits.

- `--accept-removals` applies removed keys and sections to the fragments.
- `--prefer live` resolves each conflict by taking the live file's version
  of the section, including its removal. `--prefer fragments` keeps the
  fragments' version and discards the live edit to that section.
- `--dry-run` lists what it would change and writes nothing: no fragment,
  no `scheme.conf` line, no backup.

`build --dry-run` previews capture the same way. It exits 0 when capture
would go through and 5 when it would stop.

## When `drift = refuse`

The P1 behaviour: `build` backs up the live file as
`~/.aws/config.awsconfd-drift.N`, prints which sections and keys were added,
changed or removed, and exits 5. Nested settings are reported as
`s3.max_concurrent_requests`; a change to comments or blank lines only is
reported as `comments or whitespace only`. Keep the edits with
`awsconfd capture`, or by copying them into a fragment and rebuilding.
Discard them with `awsconfd build --force`. `build --dry-run` reports and
writes nothing, not even the backup.

## Other commands

| Command | On drift |
|---|---|
| `status` | Shows `drift: DETECTED`, the edits, and what the next build will capture or what it is waiting on. Also shows `drift mode` |
| `status --check` | Exits 5 (drift is checked before staleness, which is 4) |
| `doctor` | Reports drift as blocking and exits 5, or 3 if validation also fails |
| `add-sso`, `add-profile`, `apply`, `enable`, `disable`, `migrate` | With `drift = capture`: capture and rebuild first, then run. If capture stops, they refuse before changing any fragment, and exit 5. With `refuse` or `overwrite`: refuse, and exit 5 |

`status` also reports the config as stale when the live file is newer than
the last build, so the next prompt or watcher run picks the edit up.

## The shell hook and the watcher

The prompt hook notices when `~/.aws/config` is newer than the last build
and runs `awsconfd build --quiet --hook`. With `drift = capture`, the edit
is captured at that prompt, with one line:

```
INFO: awsconfd captured 1 edit(s) made outside awsconfd into ~/.aws/config.d
```

If capture stops, or with `drift = refuse`, it prints one warning instead:

```
WARN: ~/.aws/config was changed outside awsconfd and was not rebuilt; run 'awsconfd status' for details
```

The warning is shown once per distinct edit. Later prompts stay silent
until the file changes again or the drift is resolved.

The systemd path unit also watches `~/.aws/config` (`PathChanged=`), and
the launchd agent lists it in `WatchPaths`, so a native edit is captured
without waiting for a prompt. Run `awsconfd watch --install` again to update
units installed by an older version. The build's own write fires the unit
once more, and that build is a no-op that writes nothing, so it can't loop.

Neither the hook nor the watcher has a terminal. They never prompt, and they
never apply removals or conflicts.

## First build after upgrading

A tree built by an older awsconfd has no snapshot, so edits already in the
live file can't be told apart from fragment changes. On that first build:

- If the live file differs from the new output, it is backed up as
  `config.awsconfd-drift.N` before the rebuild, with a warning.
- If it matches, the snapshot is saved with a one-time notice.

Detection and capture work from the next build on.

## The wizards in add-sso and add-profile

`add-sso` and `add-profile` can run `aws configure sso-session` and
`aws configure sso` for you (see the README section "Using native AWS
CLI commands with awsconfd"). They use this same capture engine, but on a
staged copy of the built config rather than on `~/.aws/config`, so the
live file is never drifted by them. awsconfd shows where each section
will go and asks before it writes the fragments.

## Backups and uninstall

Drift backups use their own name, `config.awsconfd-drift.N`, so
`uninstall --purge` still restores the newest `config.awsconfd-backup.N`,
your original hand-written config. `status` counts both kinds. If the
newest drift backup already has the same content, no new copy is made.
