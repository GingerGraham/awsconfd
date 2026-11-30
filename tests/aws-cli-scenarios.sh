#!/bin/bash
# tests/aws-cli-scenarios.sh - record how an `aws` binary edits config files.
#
# Usage: tests/aws-cli-scenarios.sh <aws-binary> <empty-work-dir>
#
# Runs a fixed set of `aws configure set` and `aws configure list-profiles`
# cases, each against its own small file through AWS_CONFIG_FILE, and prints
# a transcript: the command, its exit code and the files afterwards. Paths
# are printed relative to the work directory, so two runs compare byte for
# byte.
#
# tests/fixtures/aws-cli-scenarios.golden is this transcript recorded from
# the real AWS CLI. tests/run-tests.sh checks that tests/fake-aws produces
# the same transcript, and checks the real CLI too when one is on PATH.
# dev/aws-cli-offload-notes.md explains what each case shows.
set -u

if [[ $# -ne 2 ]]; then
    echo "usage: $0 <aws-binary> <empty-work-dir>" >&2
    exit 2
fi
AWS_BIN="$1"
WORK="$2"
mkdir -p "$WORK"
cd "$WORK" || exit 1

# Nothing from the caller's environment may leak in: no real ~/.aws, no
# profile selection, no pager.
export HOME="${WORK}/home"
mkdir -p "$HOME"
unset AWS_PROFILE AWS_DEFAULT_PROFILE AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE
export AWS_PAGER=""

# _quote_arg <arg> - print an argument so it reads back as one shell word.
# Plain words print as they are; anything else is single-quoted. Used
# instead of printf %q, whose output differs between bash versions.
_quote_arg() {
    local arg="$1"
    case "$arg" in
        "" | *[!A-Za-z0-9_./:=@%+,-]*)
            printf "'%s'" "$(printf '%s' "$arg" | sed "s/'/'\\\\''/g")"
            ;;
        *)
            printf '%s' "$arg"
            ;;
    esac
}

case_number=0

# _show <file> - print a file, and say whether it ends in a newline.
_show() {
    local file="$1"
    if [[ ! -e $file ]]; then
        printf '  %s: (absent)\n' "$file"
        return 0
    fi
    printf '  %s:\n' "$file"
    if [[ ! -s $file ]]; then
        printf '    (empty)\n'
        return 0
    fi
    sed 's/^/    |/' "$file"
    if [[ -n "$(tail -c 1 "$file")" ]]; then
        printf '    (no newline at end of file)\n'
    fi
}

# Optional per-case settings, cleared after each case:
#   CASE_AWS_PROFILE   value for AWS_PROFILE during the run
#   CASE_CREDENTIALS   initial credentials file content (printf %b)
CASE_AWS_PROFILE=""
CASE_CREDENTIALS=""

# _case <title> <initial-config-or-ABSENT> <aws args...>
# Writes the initial config to config (and CASE_CREDENTIALS to
# credentials), runs aws against them, then shows both files.
_case() {
    local title="$1" initial="$2"
    shift 2
    case_number=$((case_number + 1))
    local dir="case-${case_number}"
    mkdir -p "$dir"
    if [[ $initial != "ABSENT" ]]; then
        printf '%b' "$initial" > "${dir}/config"
    fi
    if [[ -n $CASE_CREDENTIALS ]]; then
        printf '%b' "$CASE_CREDENTIALS" > "${dir}/credentials"
    fi
    printf '\n## %d. %s\n' "$case_number" "$title"
    printf '$ aws'
    local arg
    for arg in "$@"; do
        printf ' '
        _quote_arg "$arg"
    done
    printf '\n'
    if [[ -n $CASE_AWS_PROFILE ]]; then
        printf 'with AWS_PROFILE=%s\n' "$CASE_AWS_PROFILE"
    fi
    local rc=0
    (
        cd "$dir" || exit 1
        if [[ -n $CASE_AWS_PROFILE ]]; then
            export AWS_PROFILE="$CASE_AWS_PROFILE"
        fi
        AWS_CONFIG_FILE="${WORK}/${dir}/config" \
            AWS_SHARED_CREDENTIALS_FILE="${WORK}/${dir}/credentials" \
            "$AWS_BIN" "$@"
    ) > "${dir}/stdout" 2> "${dir}/stderr" || rc=$?
    printf 'exit: %d\n' "$rc"
    if [[ -s "${dir}/stdout" ]]; then
        printf '  stdout:\n'
        sed 's/^/    |/' "${dir}/stdout"
    fi
    (
        cd "$dir" || exit 1
        _show config
        _show credentials
    )
    CASE_AWS_PROFILE=""
    CASE_CREDENTIALS=""
}

BASE='# header comment\n; semicolon comment\n\n[profile keep]\n# comment inside section\nregion = eu-west-2\ns3 =\n    max_concurrent_requests = 20\n    addressing_style = path\noutput = json\n\n[sso-session other]\nsso_region = eu-west-2\n'

printf '# aws-cli-scenarios transcript\n'

_case "new profile appended to a file that lacks it" \
    "$BASE" configure set region us-east-1 --profile dev
_case "existing key replaced in place" \
    "$BASE" configure set output text --profile keep
_case "new key goes after the last key line of the section" \
    "$BASE" configure set cli_pager "" --profile keep
_case "nested key updated inside its block" \
    "$BASE" configure set s3.addressing_style virtual --profile keep
_case "new nested block added to a section" \
    '[profile dev]\nregion = a\n\n[profile other]\nregion = b\n' \
    configure set s3.max_concurrent_requests 20 --profile dev
_case "new nested key after a block that ends in a blank line" \
    '[profile dev]\nregion = a\ns3 =\n    max_concurrent_requests = 20\n\n[profile other]\nregion = b\n' \
    configure set s3.addressing_style path --profile dev
_case "--sso-session creates the sso-session section" \
    "$BASE" configure set sso_start_url https://d-1.awsapps.com/start --sso-session corp
_case "--sso-session updates an existing sso-session" \
    "$BASE" configure set sso_start_url https://d-2.awsapps.com/start --sso-session other
_case "new section when the file has no final newline" \
    '[profile a]\nregion = 1' configure set output json --profile dev
_case "new key when the file has no final newline" \
    '[profile a]\nregion = 1' configure set output json --profile a
_case "missing config file is created" \
    ABSENT configure set region eu-west-2 --profile dev
_case "aws_access_key_id goes to the credentials file" \
    '[profile dev]\nregion = a\n' configure set aws_access_key_id AKIDEXAMPLE --profile dev
_case "aws_secret_access_key goes to the credentials file" \
    '' configure set aws_secret_access_key SECRET --profile dev
_case "aws_session_token goes to the credentials file" \
    '' configure set aws_session_token TOKEN --profile dev
_case "aws_security_token goes to the credentials file" \
    '' configure set aws_security_token TOKEN --profile dev
_case "dotted profile form also goes to the credentials file" \
    '' configure set profile.dev.aws_access_key_id AKIDEXAMPLE
_case "a credential key with --sso-session stays in config" \
    '' configure set aws_access_key_id AKIDEXAMPLE --sso-session corp
_case "profile name p: written as a bare [p] section" \
    '' configure set region eu-west-2 --profile p
_case "profile name in: written as a bare [in] section" \
    '' configure set region eu-west-2 --profile in
_case "profile name plugins: written as a bare [plugins] section" \
    '' configure set region eu-west-2 --profile plugins
_case "profile name pre: written normally" \
    '' configure set region eu-west-2 --profile pre
_case "--profile default writes [default], not [profile default]" \
    '[profile default]\nregion = z\n' configure set region a --profile default
_case "dotted default form" \
    '' configure set default.region eu-west-2
_case "dotted profile form" \
    '' configure set profile.dev.region eu-west-2
_case "value containing spaces and an equals sign" \
    '' configure set credential_process "/usr/bin/helper --mode=x arg" --profile dev
_case "empty value is written as key = (nothing)" \
    '[profile dev]\nregion = a\n' configure set region "" --profile dev
_case "padded alignment is lost on the replaced line only" \
    '[profile dev]\nsso_session    = corp\nregion         = a\n' configure set region b --profile dev
_case "inline comment on a replaced line is lost, comment lines stay" \
    '[profile dev]\nregion = a ; note\n# keep me\noutput = json # trailing\n' \
    configure set region b --profile dev
_case "key match is case-sensitive: Region and region both end up present" \
    '[profile dev]\nRegion = a\n' configure set region b --profile dev
_case "a duplicate section makes the file unparseable: nothing is written" \
    '[profile dev]\nregion = a\n\n[profile dev]\noutput = json\n' configure set region b --profile dev
_case "profile name with a space is single-quoted" \
    '' configure set region eu-west-2 --profile "my prof"
_case "sso_session defined in another file does not matter" \
    '[profile dev]\nsso_session = elsewhere\nsso_account_id = 111122223333\nsso_role_name = Admin\n' \
    configure set region eu-west-1 --profile dev
_case "no unset subcommand" \
    '[profile dev]\nregion = a\n' configure unset region --profile dev
_case "new key at end of file goes two lines after the last key line" \
    '[profile dev]\nregion = a\n\n# trailing comment\n# another\n' configure set output json --profile dev
_case "a commented-out key line counts as the last key line" \
    '[profile dev]\nregion = a\n# output = text\n\n[profile other]\nregion = b\n' \
    configure set cli_pager x --profile dev
_case "an indented header is not matched, so a second section is appended" \
    '  [profile dev]\n  region = a\n' configure set output json --profile dev
_case "an indented key is matched and loses its indent" \
    '[profile dev]\n  region = a\n' configure set region b --profile dev
CASE_AWS_PROFILE=dev
_case "AWS_PROFILE picks the section when --profile is absent" \
    '[profile dev]\nregion = a\n' configure set output json
CASE_AWS_PROFILE=other
_case "--profile wins over AWS_PROFILE" \
    '[profile dev]\nregion = a\n' configure set output json --profile dev
CASE_CREDENTIALS='[credonly]\naws_access_key_id = AKIDEXAMPLE\n[a]\naws_access_key_id = AKIDEXAMPLE\n'
_case "list-profiles adds credentials-only profiles after config ones" \
    '[profile a]\nregion = 1\n[default]\nregion = 2\n' configure list-profiles
_case "list-profiles: which sections count as profiles" \
    "[profile a]\nregion = 1\n[sso-session corp]\nsso_region = x\n[p]\nregion = 2\n[profile b c]\nregion = 3\n[profile 'd e']\nregion = 4\n[services s]\nx = 1\n[default]\nregion = 5\n" \
    configure list-profiles
_case "list-profiles on an unparseable file" \
    '[profile a]\nregion = 1\n\n[profile a]\nregion = 2\n' configure list-profiles
