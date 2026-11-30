# Using awsconfd with workbench

awsconfd works on its own: `install.sh`, nothing else needed. If you also
use [workbench](https://github.com/GingerGraham/workbench-core) (`wb`), awsconfd
can be tracked as a module so the shell integration comes with it. Nothing
in the `awsconfd` script depends on workbench.

## Adding it

```bash
wb add awsconfd https://github.com/GingerGraham/awsconfd.git
```

Until the first release tag exists, follow `main` instead:

```bash
wb track awsconfd --branch main
```

Update and remove it with `wb update awsconfd` and `wb remove awsconfd`.

## What you get

- An `awsconfd` shell function in every interactive bash and zsh. It calls
  the copy workbench keeps current, so updates take effect without
  reinstalling.
- The prompt-time rebuild check, which is what
  `eval "$(awsconfd hook bash)"` does for a standalone install. No rc-file
  edit is needed.
- Tab completion for subcommands, flags, and fragment names. `disable`
  offers enabled fragments and `enable` offers disabled ones.
- `wb tools install awsconfd`, which links `~/.local/bin/awsconfd` to
  workbench's copy so scripts and cron can call it.
- `wb module info awsconfd` and `wb module docs awsconfd [topic]`. Each page
  in this `docs/` directory is a topic, including this one:
  `wb module docs awsconfd workbench`.

workbench installs no systemd or launchd units for you. The watcher stays
a command you run yourself: `awsconfd watch --install`. See
[`watcher.md`](watcher.md).

## Moving from a standalone install

1. If you want `wb tools install awsconfd` to link workbench's copy, remove
   the existing `~/.local/bin/awsconfd` first. The installer never replaces
   a file it didn't create.
2. Your `eval "$(awsconfd hook bash)"` line in `~/.bashrc` can stay or go.
   The hook deduplicates itself, so having both is harmless.
3. If you installed the watcher, run `awsconfd watch --install` once more
   from the workbench copy. The units then point through
   `~/.local/share/workbench/modules/awsconfd/current/`, so they keep working
   after updates. A unit that pointed at a pinned snapshot would break once
   workbench prunes old snapshots.

## Overrides

workbench copies `shell/overrides.sh` to
`~/.config/workbench/local/overrides/awsconfd.sh` once and never changes it
again. Uncomment what you want there:

```bash
# Stop the prompt-time rebuild check (rebuild with 'awsconfd build' instead):
# export AWSCONFD_HOOK_DISABLE=1

# Keep fragments somewhere other than the directory next to ~/.aws/config:
# export AWSCONFD_CONFIG_DIR="${HOME}/.aws/config.d"
```

## Removing

Remove the watcher **before** removing the module:

```bash
awsconfd watch --uninstall
wb remove awsconfd
```

If you do it the other way round, the units still point at a path that no
longer exists. `awsconfd uninstall` on a workbench-managed copy reminds you
of this, and of `rm ~/.local/bin/awsconfd` if you linked it with
`wb tools install awsconfd`.
