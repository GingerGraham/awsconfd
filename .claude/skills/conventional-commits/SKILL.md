---
name: conventional-commits
description: Use before writing any commit message or PR title in awsconfd. Covers Conventional Commit grammar, why the PR title matters (squash-merge), and which type maps to which version bump.
---

# Conventional Commits & PR titles — awsconfd

The release pipeline (workbench-core's shared `module-release.yml`, called
from `.github/workflows/release.yml`) parses every commit since the last
`vX.Y.Z` tag and releases at the highest severity found.

| `type` | Severity |
|---|---|
| `feat` | minor |
| `fix`, `perf` | patch |
| `refactor`, `docs`, `test`, `chore`, `ci`, `build` | none |
| any type with `!`, or a `BREAKING CHANGE:` footer | major |

Scope is optional and unvalidated; omit it unless it clarifies.

PRs are squash-merged, and the squash commit is the **PR title**, so the
title must be a valid header too. `pr-check.yml` fails the PR otherwise.

Before opening a PR:

- [ ] Every commit is `type[(scope)][!]: subject`.
- [ ] The PR title is too.
- [ ] `CHANGELOG.md` `[Unreleased]` has an entry for anything user-facing
      (the release pipeline refuses an empty one).
- [ ] `awsconfd.sha256` matches `awsconfd`.
