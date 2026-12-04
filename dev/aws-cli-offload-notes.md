# AWS CLI offload notes: `aws configure set` against fragment files

Phase P0 of the action plan "awsconfd action plan: drift capture and AWS CLI
offload" (30 Nov 2026). Before P3 hands key writing to `aws configure set`,
this records what the real CLI does to a single fragment file, so later
phases build on observed behaviour rather than assumptions.

Recorded on 30 Nov 2026 with the official Linux x86_64 builds of AWS CLI
2.42.7 (latest at the time), 2.34.22 and 2.34.21, each run with
`AWS_CONFIG_FILE` pointed at one small file.

## How to reproduce

```bash
tests/aws-cli-scenarios.sh "$(command -v aws)" "$(mktemp -d)"
```

The script runs 42 fixed cases and prints the command, exit code and the
resulting config and credentials files for each. It isolates every run:
`HOME` is a temp directory, `AWS_PROFILE` is unset, and each case has its own
`AWS_CONFIG_FILE` and `AWS_SHARED_CREDENTIALS_FILE`.

- `tests/fixtures/aws-cli-scenarios.golden` is the transcript from 2.42.7.
- `tests/fake-aws` is a bash port of the CLI's config writer.
  `tests/run-tests.sh` checks that it reproduces the golden transcript byte
  for byte.
- `AWSCONFD_TEST_REAL_AWS=1 make test` also checks the `aws` on `PATH`
  against the golden transcript. Use it when a new CLI release comes out.
  It is opt-in, because edge cases change between releases (see "Version
  differences").

Case numbers below refer to the transcript.

## Answers to the P0 questions

### 1. Creates `[profile x]` and `[sso-session name]` (yes)

- `--profile dev` on a file without that section appends `[profile dev]` at
  the end of the file (case 1). A missing file, and its parent directory,
  are created with mode 0600 (case 11).
- `--sso-session corp` appends `[sso-session corp]` (case 7) or updates an
  existing one (case 8).
- New sections are appended **with no blank line before them** (cases 1, 7,
  9). If the file has no final newline, one is added first.
- `--profile default` writes `[default]`. An existing `[profile default]` is
  not matched, so both end up in the file (case 22).
- A profile name with a space is written as `[profile 'my prof']`, single
  quoted (case 31).

### 2. Leaves the rest of the file alone (yes, with layout caveats)

- Comments, blank lines and other sections are untouched (cases 1 to 8).
- A nested block (`s3 =` plus indented keys) is preserved. A nested key is
  updated inside its block (case 4), and `s3.key` adds a new block (case 5).
- The file is rewritten in place, so its inode and mode are kept (checked
  by hand with `stat`; not part of the transcript).
- An existing key is replaced in place as `key = value`. Padding used for
  alignment is lost on that line only (case 27), and so is an inline
  comment on that line (case 28). Separate comment lines stay.
- A new key goes directly after the last key line of the section (case 3),
  before trailing blank and comment lines. A commented-out key line such as
  `# output = text` counts as a key line (case 35).
- At the end of the file the rule is different: the new key goes **two**
  lines after the last key line, which puts it after a blank line and
  before trailing comments (case 34).

### 3. `sso_session` defined in another file (works)

`configure set` does not resolve the session, so a profile that references an
`sso_session` in a different fragment is updated normally (case 32).

### 4. Keys redirected to the credentials file

These four keys go to `AWS_SHARED_CREDENTIALS_FILE` as a bare `[dev]`
section, and the config file is not touched (cases 12 to 16):
`aws_access_key_id`, `aws_secret_access_key`, `aws_session_token`,
`aws_security_token`. The dotted form `profile.dev.aws_access_key_id` is
redirected too.

Two exceptions mean awsconfd must refuse these keys itself, before calling
the CLI, on both writers:

- With `--sso-session`, a credential key is written into the
  `[sso-session ...]` section of the config file (case 17).
- 2.34.22 writes `aws_security_token` into the config file. 2.42.7 sends it
  to the credentials file. See "Version differences".

### 5. No `unset` (confirmed)

`aws configure unset` exits 252 with `Found invalid choice 'unset'` (case
33). Setting a value to `""` leaves `key = ` in the file rather than removing
it (case 26). Key and section removal stays with awsconfd's
`_section_delete`.

### 6. Minimum version for `--sso-session` is 2.34.22 (confirmed)

- 2.34.21: `configure set ... --sso-session corp` exits 252 with
  `Unknown options: --sso-session, corp` and writes nothing.
- 2.34.22: works.
- On 2.34.21 the dotted form `sso-session.corp.sso_region` does not fail.
  It writes `sso-session = eu-west-2` into `[default]`. So awsconfd must not
  fall back to the dotted form on older versions.

Parse `aws --version` (first field, `aws-cli/X.Y.Z`) and compare
numerically. `--version` prints to stdout and exits 0.

## Findings that change the P3 design

These are not in the plan yet. They matter for P3 (`_aws_set`) and for the
requirement that both writers produce identical fragments.

1. **Profile names that are substrings of `plugins` are written as bare
   sections.** `--profile p` writes `[p]`, not `[profile p]`. The same
   applies to `in`, `s`, `lu`, `plugin`, `plugins` and any other substring
   (cases 18 to 21). The CLI tests `profile in PREDEFINED_SECTION_NAMES`, and
   that constant behaves as the string `"plugins"`. A bare `[p]` is not a
   profile to the CLI, so `list-profiles` does not show it (case 41). The
   dotted form has the same check. P3 must use the built-in writer for these
   names.

2. **`AWS_PROFILE` redirects writes.** Without `--profile`, `configure set`
   writes to the profile named by `AWS_PROFILE` (case 38). The plan already
   says to unset it. P3 should also always pass `--profile` or
   `--sso-session`.

3. **Layout differs from `_section_upsert`.** The built-in writer re-renders a
   section in canonical key order and separates sections with a blank line.
   The CLI appends keys at the end of a section and appends sections with no
   separator. "Identical fragments" therefore needs one of:
   - a normalisation pass after either writer (re-render the touched section
     with `_render_section`), or
   - a built-in writer that copies the CLI's placement rules.
   Normalising is simpler and keeps fragment layout under awsconfd's control.
   Decide this at the start of P3.

4. **Nested blocks followed by a blank line.** Adding a key to a nested block
   that ends in a blank line puts the key after the blank line and removes
   the visual gap before the next section (case 6). The file still parses.
   The normalisation in finding 3 would tidy this too.

5. **Key matching is case-sensitive, parsing is not.** With `Region = a`
   present, setting `region` adds a second line (case 29). The CLI's own
   parser treats keys case-insensitively, so the file is then unparseable
   and every later `aws` call against it fails. P3 should match keys
   case-insensitively before calling the CLI.

6. **An unparseable file blocks writes.** A duplicate section or duplicate
   key makes `configure set` exit 255 with `Unable to parse config file`
   and write nothing (case 30). `list-profiles` fails the same way (case 42).
   awsconfd's validation already rejects these, but `_aws_set` should treat
   exit 255 as "fall back or stop", never as success.

7. **An indented section header is not matched.** `  [profile dev]` is not
   found, so a second `[profile dev]` is appended (case 36). awsconfd writes
   headers at column 0, so this only matters for hand-edited fragments.
   An indented key is matched and loses its indent (case 37).

### How P3 settled these (Dec 2026)

- Finding 3: the built-in writer is a port of the CLI's ConfigFileWriter
  (the same code as `tests/fake-aws`), not a normalisation pass. awsconfd
  appends a missing section header itself, with a blank line before it,
  and then sets keys one at a time, so both writers start from the same
  file and produce the same bytes.
- Findings 1 and 7, and names the CLI quotes or maps to `[default]`: the
  built-in writer is used for these (`_aws_set_fits`). An indented or
  oddly spaced header is rewritten as `[header]` before either writer runs.
- Finding 5: a key spelled with other capitals is renamed before either
  writer runs (`_set_key_prepare`).
- Finding 6: any non-zero exit from the CLI stops the command and nothing
  is installed; there is no silent fallback.
- Capture: plain `key = value` changes go through `_set_key`; nested units
  and whole new sections are still copied verbatim, since `configure set`
  can't drop a removed sub-key.

## `list-profiles`

- Lists `[default]` and `[profile NAME]` sections in file order, then
  sections from the credentials file that are not already listed (case 40).
- Skips `[sso-session ...]`, `[services ...]` and bare sections such as
  `[p]` (case 41).
- Skips `[profile b c]` (unquoted name with a space) but lists
  `[profile 'd e']` as `d e`.
- Exits 255 on an unparseable file (case 42).

P5 compares this list with awsconfd's own parse, so awsconfd's parser must
apply the same rules to names with spaces.

## Version differences

| Behaviour | 2.34.21 | 2.34.22 | 2.42.7 |
| --- | --- | --- | --- |
| `configure set --sso-session` | rejected (exit 252) | works | works |
| `aws_security_token` goes to | not tested | config file | credentials file |

Everything else in the transcript is identical on 2.34.22 and 2.42.7. The
release that moved `aws_security_token` was not bisected, since awsconfd
refuses all four credential keys regardless.

## `tests/fake-aws`

A bash stand-in for the CLI, linked onto `PATH` as `aws` by
`make_fake_aws_bin` in `tests/run-tests.sh`. It supports `--version`,
`configure set` (with `--profile` and `--sso-session`) and
`configure list-profiles`, and follows 2.42.7 behaviour, including the quirks
above. Anything else exits 252.

| Variable | Effect |
| --- | --- |
| `FAKE_AWS_VERSION` | Version to report (default 2.42.7). Below 2.34.22, `--sso-session` is rejected. |
| `FAKE_AWS_LOG` | Appends each call, arguments shell-quoted, one line per call. |
| `FAKE_AWS_EXIT` | Exits with this code after logging, and does nothing else. |

P4 will need scripted wizard output from the fake. Add it there.
