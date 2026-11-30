## Summary

<!-- What changes, and why. -->

## Related

<!-- Issues, discussions, or the review item this addresses. -->

## Type of change

The PR title decides the release severity, because PRs are squash-merged.

- [ ] `feat` - new user-facing behaviour (minor release)
- [ ] `fix` / `perf` - bug fix or performance change (patch release)
- [ ] `docs` / `chore` / `ci` / `test` / `refactor` / `build` - no release
- [ ] Breaking change (`!` in the title, or a `BREAKING CHANGE:` footer; major release)

## Checklist

- [ ] The PR title is a Conventional Commit: `type[(scope)][!]: subject`
- [ ] `CHANGELOG.md` has an `[Unreleased]` entry if the change is user-facing
- [ ] `bash tests/run-tests.sh` passes
- [ ] `awsconfd.sha256` matches `awsconfd` (`make hash`)
- [ ] `awsconfd` and `install.sh` follow the bash 3.2 rules in `AGENTS.md`
- [ ] The standalone install path is unaffected, or the README is updated
- [ ] Changes to `workbench.yml` or `shell/` follow `dev/workbench-patterns.md`

## How was this tested

<!-- Commands you ran, platforms (Linux distro, macOS, WSL2), and anything you could not test. -->
