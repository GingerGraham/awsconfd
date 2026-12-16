# Validation rules

Two commands surface validation: `awsconfd doctor` runs everything below and
reports it verbosely. `awsconfd build` runs the **blocking** rules only,
silently, before assembling - warnings never appear on a plain `build`, only
on `doctor`. This is deliberate: `build` is what the watcher calls on every
login and every fragment change, and a wall of advisory text on every login
would train you to ignore it.

Every blocking rule reports **all** violations before exiting, not just the
first, and names the offending file and line.

If you need help choosing between `source_profile`, `credential_source`, and
`credential_process`, see [`docs/auth-paths.md`](auth-paths.md).

## Auto-fixable - `doctor --fix`

`build` never performs these (constraint 2.4: build must never write inside
`config.d`). Only `doctor --fix` does.

| #   | Condition                          | Fix           |
| --- | ---------------------------------- | ------------- |
| F1  | Fragment lacks a trailing newline  | Append one    |
| F2  | Fragment has CRLF line endings     | Rewrite as LF |
| F3  | Fragment mode is not `0600`        | `chmod 0600`  |
| F4  | `config.d` mode is not `0700`      | `chmod 0700`  |
| F5  | `~/.aws/config` mode is not `0600` | `chmod 0600`  |

F1 is compensated for at assembly time regardless (a missing trailing
newline never breaks a build), so an unfixed F1 is cosmetic only.

## Blocking - `build` refuses, exit 3

| #   | Condition                                                                                                                                 | Message includes                                                             |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| B1  | Duplicate `[default]` across fragments                                                                                                    | both filenames                                                               |
| B2  | Duplicate `[profile x]` across fragments                                                                                                  | profile name, both filenames                                                 |
| B3  | Duplicate `[sso-session y]` across fragments                                                                                              | session name, both filenames                                                 |
| B4  | `sso_session = y` where `[sso-session y]` is defined nowhere                                                                              | suggests `awsconfd add-sso y`                                                |
| B5  | A profile has `sso_session` but lacks `sso_account_id` or `sso_role_name`                                                                 | which key is missing                                                         |
| B6  | A profile has both `sso_session` and `sso_start_url`                                                                                      | mutually exclusive - remove one                                              |
| B7  | A profile has `role_arn` but neither `source_profile` nor `credential_source`                                                             | both alternatives named                                                      |
| B8  | `source_profile = z` where `z` is undefined in both config.d and the shared credentials file (or `[default]` is undefined in both places) | the undefined name                                                           |
| B9  | `scheme.conf` declares overlapping ranges                                                                                                 | both entries                                                                 |
| B10 | `--strict` (or `strict = true` in scheme.conf) and a fragment's prefix falls outside every declared range                                 | the prefix, since there's no single "nearest" range in an arbitrary manifest |
| B11 | A profile has `credential_source` set to anything other than `Environment`, `Ec2InstanceMetadata`, or `EcsContainer`                      | the invalid value                                                            |

`--strict` with no `scheme.conf` at all is a **usage error** (exit 2), not a
validation failure - there's nothing to enforce.

## Advisory - warn, exit 0

| #   | Condition                                                                                                |
| --- | -------------------------------------------------------------------------------------------------------- |
| W1  | Filename doesn't match `^[0-9]{2}-[a-z0-9][a-z0-9._-]*\.conf$`                                           |
| W2  | Fragment prefix outside every declared range (non-strict only - see B10)                                 |
| W3  | No `region` resolvable for a profile (neither the profile nor `[default]`; env vars may still supply it) |
| W4  | Unknown section type - anything other than `default`/`profile`/`sso-session`/`services`                  |
| W5  | A `[sso-session]` is defined but referenced by no profile                                                |
| W6  | `sso_registration_scopes` absent from an `[sso-session]`                                                 |
| W7  | `config.d` contains a file that is neither `*.conf` nor `*.conf.disabled`                                |
| W8  | A profile has `login_session` and also `sso_session`, `role_arn` or `credential_process`                 |

W8: `aws login` writes `login_session`. AWS doesn't document which setting
the CLI uses when a profile also has another way to get credentials, so
this is a warning until it does.

## `credential_process` notes

`credential_process` profiles are supported as first-class `[profile ...]`
fragments. `awsconfd` validates their normal profile shape and region
resolution, but it does **not** execute the command during `build` or
`doctor`. If the command is malformed, missing from `PATH`, or returns bad
JSON at runtime, the AWS CLI will report that when the profile is used.

Because fragments are plain text, treat `credential_process` command strings
as configuration, not a secret store. `awsconfd` keeps fragments mode `0600`,
but they are not encrypted. If a command line embeds credentials or other
sensitive material directly, that risk is yours to manage.

## AWS CLI check - blocking, before install

When AWS CLI v2 is on `PATH`, `build` runs
`aws configure list-profiles` against the config it is about to install,
before moving it into place. The build stops with exit 3, and
`~/.aws/config` is left as it was, when:

- the AWS CLI exits non-zero, which usually means it can't parse the file
  (its message is shown), or
- the profiles the AWS CLI lists differ from the profiles `awsconfd` parsed
  from the fragments. The message names the profiles only one side sees.
  This is almost certainly a bug in `awsconfd`'s parser; please report it.

The check reads only the generated config: the AWS CLI is given an empty
credentials file, and `AWS_PROFILE` and `AWS_DEFAULT_PROFILE` are unset for
it. It runs only when `build` would change the file, so a no-op build never
starts the AWS CLI.

The check is skipped, silently (or with a `--verbose` note), when:

- `aws` is not on `PATH` (the AWS CLI is optional),
- `aws --version` reports version 1, or no version,
- `build --no-aws-check` is used, or
- `AWSCONFD_AWS_CHECK=off` is set. Any value other than `auto` or `off` is
  a usage error (exit 2).

`build --dry-run` runs the check too, and reports exit 3 instead of the
preview when it fails. The shell hook prints one warning for each rejected
config, not one at every prompt, and doesn't start the AWS CLI again until
the fragments change.

## How `add-sso` and `add-profile` update a section

`add-sso` and `add-profile` write one key at a time, the way
`aws configure set` does (and, when AWS CLI 2.34.22 or later is on `PATH`,
with `aws configure set` itself). On an existing section, a key that is
already there is replaced where it stands, and a new key goes after the
section's last key. Comments, hand-added keys and nested blocks (an `s3 =`
sub-block) are left as they are. See "Which writer is used" in the README.
