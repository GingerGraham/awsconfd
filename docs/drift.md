# Drift: edits made outside awsconfd

Native commands write to `~/.aws/config` directly. `aws configure set`,
`aws configure sso`, `aws login` and Granted all do this. Their edits are
not in any fragment, so a rebuild would replace them.

awsconfd calls this **drift** and refuses to rebuild over it.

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

## What happens on drift

`awsconfd build`:

1. Backs up the live file as `~/.aws/config.awsconfd-drift.N`. If the newest
   drift backup already has the same content, no new copy is made.
2. Prints a report of the sections and keys that were added, changed or
   removed. Values are not printed.
3. Leaves the live file alone and exits with status **5**.

Example:

```
ERROR: ~/.aws/config was changed outside awsconfd since the last build:
  key added:       [profile dev] login_session
  key changed:     [profile dev] region
  section added:   [profile new-account]
  These changes are not in any fragment, so a rebuild would lose them.
  To keep them, copy them into a fragment in ~/.aws/config.d.
  Then run 'awsconfd build --force'. It backs up ~/.aws/config first.
ERROR: build: not rebuilt; the current file is backed up at ~/.aws/config.awsconfd-drift.1
```

Nested settings (the indented lines under `s3 =`) are reported as
`s3.max_concurrent_requests`. A change to comments or blank lines only is
reported as `comments or whitespace only`.

## Resolving it

Either:

- Copy the changes you want to keep into a fragment, then run
  `awsconfd build`. If the new output matches the live file, the build
  goes ahead without `--force`. Otherwise run `awsconfd build --force`.
- Or discard them: `awsconfd build --force` backs up the live file and
  rebuilds it from the fragments.

`awsconfd build --dry-run` prints the report and writes nothing, not even
the backup. `--dry-run --force` also previews the rebuilt file.

## Other commands

| Command | On drift |
|---|---|
| `status` | Shows `drift: DETECTED` and the report |
| `status --check` | Exits 5 (drift is checked before staleness, which is 4) |
| `doctor` | Reports drift as blocking and exits 5, or 3 if validation also fails |
| `add-sso`, `add-profile`, `apply`, `enable`, `disable`, `migrate` | Refuse before changing any fragment, and exit 5 |

## The shell hook

The prompt hook also notices when `~/.aws/config` is newer than the last
build. It then runs `awsconfd build --quiet --hook`, which prints one line
on drift:

```
WARN: ~/.aws/config was changed outside awsconfd and was not rebuilt; run 'awsconfd status' for details
```

The warning is shown once per distinct edit. Later prompts stay silent
until the file changes again or the drift is resolved.

## First build after upgrading

A tree built by an older awsconfd has no snapshot, so edits already in the
live file can't be told apart from fragment changes. On that first build:

- If the live file differs from the new output, it is backed up as
  `config.awsconfd-drift.N` before the rebuild, with a warning.
- If it matches, the snapshot is saved with a one-time notice.

Detection works from the next build on.

## Backups and uninstall

Drift backups use their own name, `config.awsconfd-drift.N`, so
`uninstall --purge` still restores the newest `config.awsconfd-backup.N`,
your original hand-written config. `status` counts both kinds.
