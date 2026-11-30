# Security policy

## Supported versions

Only the latest release receives fixes.

## Reporting a vulnerability

Please use GitHub's private vulnerability reporting: open the repository's
**Security** tab and choose **Report a vulnerability**. Don't open a public
issue for a security problem.

This is maintained by one person on a best-effort basis. I'll acknowledge a
report as soon as I can, but I can't promise a response time.

## What to know before you install

- **`install.sh` is meant to be read before you pipe it to a shell.** The
  README links the raw script. It downloads `awsconfd` and `awsconfd.sha256`
  from the same release and verifies the SHA-256. That catches a corrupted or
  truncated download. It is an integrity check, not a signature: it doesn't
  prove who published the files.
- **The watcher is opt-in.** `awsconfd watch --install` writes user-level
  systemd or launchd units, and only when you run it. Nothing installs it
  for you, and `awsconfd watch --uninstall` removes it.
- **Under workbench,** the integration adds no workbench hook and deploys no
  files outside workbench's own directories. The only file written outside
  them is the `~/.local/bin/awsconfd` link, and only when you run
  `wb tools install awsconfd`.
- awsconfd writes `~/.aws/config` and reads fragments in `~/.aws/config.d/`.
  Those fragments can contain account IDs and SSO URLs. It never reads or
  writes credentials.

## Automated checks

Every pull request runs gitleaks (secrets), ClamAV (malware), a
dangerous-shell-pattern scan, shellcheck, and the test suite.
