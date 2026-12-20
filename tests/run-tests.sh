#!/bin/bash
# tests/run-tests.sh - awsconfd test suite.
# Plain bash, no framework, no dependencies. Exit 0 on pass.
# Each test runs in a fresh temp HOME-alike via AWSCONFD_CONFIG_DIR /
# AWSCONFD_CONFIG_FILE / XDG_CONFIG_HOME, so tests never touch the real
# ~/.aws or ~/.config.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd -P)"
BIN="${REPO_DIR}/awsconfd"

PASS=0
FAIL=0
FAILED_NAMES=()

TESTROOT="$(mktemp -d "${TMPDIR:-/tmp}/awsconfd-tests.XXXXXX")"
trap 'rm -rf "$TESTROOT"' EXIT

# --- test harness -----------------------------------------------------

_case_dir=""
_case_home=""

setup_case() {
    local name="$1"
    _case_dir="${TESTROOT}/${name}"
    mkdir -p "$_case_dir"
    _case_home="$_case_dir/home"
    mkdir -p "$_case_home"
    export HOME="$_case_home"
    export AWSCONFD_CONFIG_FILE="${_case_home}/.aws/config"
    export XDG_CONFIG_HOME="${_case_home}/.config"
    unset AWSCONFD_CONFIG_DIR AWS_CONFIG_FILE AWS_PROFILE AWS_DEFAULT_PROFILE
    # CI runners often have a real AWS CLI on PATH. Tests use the built-in
    # writer unless they put tests/fake-aws on PATH and ask for another.
    export AWSCONFD_WRITER=builtin
    # Likewise, build's AWS CLI check (plan P5) is off unless a test puts
    # tests/fake-aws on PATH and turns it on.
    export AWSCONFD_AWS_CHECK=off
    # Tests intentionally leave AWSCONFD_CONFIG_DIR unset so the binary
    # derives it itself (exercising A6.2's re-derivation). CONFIG_D below
    # is the test script's OWN local knowledge of where that will land,
    # used only for setting up/inspecting fixture files directly.
    CONFIG_D="${_case_home}/.aws/config.d"
}

pass() {
    PASS=$((PASS + 1))
    printf '  [PASS] %s\n' "$1"
}

fail() {
    FAIL=$((FAIL + 1))
    FAILED_NAMES+=("$1")
    printf '  [FAIL] %s\n' "$1"
    [[ -n ${2:-} ]] && printf '         %s\n' "$2"
}

assert_eq() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$desc"
    else
        fail "$desc" "expected [$expected] got [$actual]"
    fi
}

assert_exit() {
    local desc="$1" expected="$2" actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$desc"
    else
        fail "$desc" "expected exit $expected got $actual"
    fi
}

assert_contains() {
    local desc="$1" haystack="$2" needle="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        pass "$desc"
    else
        fail "$desc" "expected output to contain: $needle"
    fi
}

assert_true() {
    local desc="$1" cond="$2"
    if [[ $cond -eq 0 ]]; then
        pass "$desc"
    else
        fail "$desc"
    fi
}

section() {
    printf '\n=== %s ===\n' "$1"
}

# =============================================================================
section "Portability (A9 / spec §16)"
# =============================================================================

FORBIDDEN_PATTERNS=(
    'declare -A' 'mapfile' 'readarray' 'local -n' 'sed -i' 'readlink -f'
    'realpath' 'stat -c' 'stat -f' 'grep -P' 'sort -V' '\$\{[a-zA-Z_]+,,\}'
    '\$\{[a-zA-Z_]+\^\^\}' '\bjq\b' '\byq\b'
)
forbidden_hit=0
for pat in "${FORBIDDEN_PATTERNS[@]}"; do
    hit="$(grep -vE '^\s*#' "$BIN" "${REPO_DIR}/install.sh" 2>/dev/null | grep -En -- "$pat" || true)"
    if [[ -n $hit ]]; then
        fail "forbidden construct absent: $pat" "found: $hit"
        forbidden_hit=1
    fi
done
[[ $forbidden_hit -eq 0 ]] && pass "no forbidden bash4/GNU-only/stat/jq/yq constructs in awsconfd or install.sh (outside comments)"

if grep -Enq '^\s*\(\([a-zA-Z_]+\+\+\)\)\s*$' "$BIN"; then
    fail "no standalone ((var++)) as a statement (A0.1)"
else
    pass "no standalone ((var++)) as a statement (A0.1)"
fi

bash -n "$BIN" && pass "bash -n syntax check" || fail "bash -n syntax check"

if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -s bash -S error "$BIN" >/dev/null 2>&1; then
        pass "shellcheck -S error"
    else
        fail "shellcheck -S error" "$(shellcheck -s bash -S error "$BIN" 2>&1 | head -5)"
    fi
else
    printf '  [SKIP] shellcheck not installed\n'
fi

# =============================================================================
section "set -e survival (A0.2 / A9)"
# =============================================================================

setup_case "seteq"
"$BIN" init -y >/dev/null 2>&1
out=$("$BIN" -q status --check 2>&1); rc=$?
assert_true "status --check under -q does not crash (rc<128)" "$([[ $rc -lt 128 ]] && echo 0 || echo 1)"
out=$("$BIN" -v doctor 2>&1); rc=$?
assert_true "doctor under -v does not crash (rc<128)" "$([[ $rc -lt 128 ]] && echo 0 || echo 1)"
rm -rf "$CONFIG_D"/*.conf
out=$("$BIN" build 2>&1); rc=$?
assert_true "build over an empty config.d does not crash (rc<128)" "$([[ $rc -lt 128 ]] && echo 0 || echo 1)"

# =============================================================================
section "Build"
# =============================================================================

setup_case "build_empty"
"$BIN" init -y >/dev/null 2>&1
rm -f "$CONFIG_D"/*.conf
"$BIN" build --quiet
out="$(cat "$AWSCONFD_CONFIG_FILE")"
assert_contains "empty config.d -> banner only" "$out" "awsconfd-generated: v1"
lines_with_bracket=$(grep -c '^\[' "$AWSCONFD_CONFIG_FILE" || true)
assert_eq "empty config.d -> no section lines" "0" "$lines_with_bracket"

setup_case "build_two_fragments"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
region = eu-west-2
EOF
cat > "$CONFIG_D/10-sso.conf" << 'EOF'
[sso-session personal]
sso_start_url = https://d-123.awsapps.com/start
sso_region = eu-west-2
EOF
"$BIN" build --quiet
out="$(cat "$AWSCONFD_CONFIG_FILE")"
assert_contains "two fragments both present" "$out" "[default]"
assert_contains "two fragments both present (2)" "$out" "[sso-session personal]"
assert_contains "provenance comments present by default" "$out" "-- 00-defaults.conf"
order_ok=1
python3 -c "
import sys
t = open('$AWSCONFD_CONFIG_FILE').read()
sys.exit(0 if t.index('00-defaults.conf') < t.index('10-sso.conf') else 1)
" 2>/dev/null || order_ok=0
assert_true "fragments in LC_ALL=C filename order" "$([[ $order_ok -eq 1 ]] && echo 0 || echo 1)"

setup_case "build_no_provenance"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
region = eu-west-2
EOF
"$BIN" build --no-provenance --quiet
out="$(cat "$AWSCONFD_CONFIG_FILE")"
if [[ "$out" == *"----"* ]]; then
    fail "--no-provenance suppresses provenance lines"
else
    pass "--no-provenance suppresses provenance lines"
fi

setup_case "build_missing_trailing_newline"
"$BIN" init -y >/dev/null 2>&1
printf '[default]\nregion = eu-west-2' > "$CONFIG_D/00-defaults.conf"
before_sum=$(cksum < "$CONFIG_D/00-defaults.conf")
"$BIN" build --quiet
after_sum=$(cksum < "$CONFIG_D/00-defaults.conf")
assert_eq "fragment on disk untouched by trailing-newline compensation" "$before_sum" "$after_sum"
section_count=$(grep -c '^\[default\]' "$AWSCONFD_CONFIG_FILE")
assert_eq "missing trailing newline doesn't merge with next content" "1" "$section_count"

setup_case "build_idempotent"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
region = eu-west-2
EOF
"$BIN" build --quiet
mtime1=$(stat -c %Y "$AWSCONFD_CONFIG_FILE" 2>/dev/null || stat -f %m "$AWSCONFD_CONFIG_FILE")
sleep 1.1
"$BIN" build --quiet
mtime2=$(stat -c %Y "$AWSCONFD_CONFIG_FILE" 2>/dev/null || stat -f %m "$AWSCONFD_CONFIG_FILE")
assert_eq "idempotency: second build does not change output mtime" "$mtime1" "$mtime2"

setup_case "build_deterministic"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
region = eu-west-2
EOF
"$BIN" build --quiet
cp "$AWSCONFD_CONFIG_FILE" "${_case_dir}/first.txt"
rm -f "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet
cmp -s "${_case_dir}/first.txt" "$AWSCONFD_CONFIG_FILE" && pass "determinism: rebuild from same input is byte-identical" || fail "determinism: rebuild from same input is byte-identical"

setup_case "build_nested_settings"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-p.conf" << 'EOF'
[profile withs3]
region = eu-west-2
s3 =
    max_concurrent_requests = 20
    max_queue_size = 10000
EOF
"$BIN" build --quiet
out="$(cat "$AWSCONFD_CONFIG_FILE")"
assert_contains "nested s3 block passed through verbatim" "$out" "max_concurrent_requests = 20"

setup_case "build_disabled_and_dotfiles_excluded"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-p.conf" << 'EOF'
[profile keepme]
region = eu-west-2
EOF
cat > "$CONFIG_D/21-off.conf.disabled" << 'EOF'
[profile excluded]
region = eu-west-2
EOF
printf 'junk' > "$CONFIG_D/.hidden"
"$BIN" build --quiet
out="$(cat "$AWSCONFD_CONFIG_FILE")"
if [[ "$out" == *"[profile excluded]"* ]]; then
    fail "*.conf.disabled excluded from build"
else
    pass "*.conf.disabled excluded from build"
fi

setup_case "build_dry_run_writes_nothing"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-p.conf" << 'EOF'
[profile p]
region = eu-west-2
EOF
rm -f "$AWSCONFD_CONFIG_FILE"
dry_out="$("$BIN" build --dry-run --quiet)"
assert_true "--dry-run writes nothing" "$([[ ! -f $AWSCONFD_CONFIG_FILE ]] && echo 0 || echo 1)"
assert_contains "--dry-run prints assembled content" "$dry_out" "[profile p]"

setup_case "build_quiet_after_subcommand"
"$BIN" init -y >/dev/null 2>&1
"$BIN" build --quiet
assert_exit "build --quiet (flag AFTER subcommand, A6.1 regression) exits 0" "0" "$?"

# =============================================================================
section "Validation"
# =============================================================================

setup_case "validate_dup_profile_blocks"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile dup]
region = eu-west-2
EOF
cat > "$CONFIG_D/21-b.conf" << 'EOF'
[profile dup]
region = us-east-1
EOF
cp "$AWSCONFD_CONFIG_FILE" "${_case_dir}/before.txt"
"$BIN" build --quiet 2>"${_case_dir}/err.txt"
rc=$?
assert_exit "B2 duplicate profile: build exits 3" "3" "$rc"
assert_contains "B2 message present" "$(cat "${_case_dir}/err.txt")" "B2"
cmp -s "${_case_dir}/before.txt" "$AWSCONFD_CONFIG_FILE" && pass "B2 failure leaves output file byte-unchanged" || fail "B2 failure leaves output file byte-unchanged"

setup_case "validate_b4_missing_sso_session"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile orphan]
sso_session = ghost
sso_account_id = 111122223333
sso_role_name = Foo
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
rc=$?
assert_exit "B4 missing sso-session: exit 3" "3" "$rc"
assert_contains "B4 message present" "$err" "B4"

setup_case "validate_b5_missing_account_id"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile incomplete]
sso_session = personal
sso_role_name = Foo
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
assert_contains "B5 missing sso_account_id" "$err" "B5"

setup_case "validate_b6_legacy_and_modern"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile mixed]
sso_session = personal
sso_account_id = 111122223333
sso_role_name = Foo
sso_start_url = https://legacy.example.com/start
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
assert_contains "B6 both sso_session and sso_start_url" "$err" "B6"

setup_case "validate_b7_role_arn_no_source"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile assumed]
role_arn = arn:aws:iam::111122223333:role/Foo
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
assert_contains "B7 role_arn without source_profile/credential_source" "$err" "B7"

setup_case "validate_b8_undefined_source_profile"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile assumed]
role_arn = arn:aws:iam::111122223333:role/Foo
source_profile = doesnotexist
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
assert_contains "B8 undefined source_profile" "$err" "B8"

setup_case "validate_b8_source_profile_in_credentials_file"
"$BIN" init -y >/dev/null 2>&1
mkdir -p "$_case_home/.aws"
cat > "$_case_home/.aws/credentials" << 'EOF'
[legacy]
aws_access_key_id = AKIAEXAMPLE
aws_secret_access_key = secret
EOF
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile assumed]
role_arn = arn:aws:iam::111122223333:role/Foo
source_profile = legacy
region = eu-west-2
EOF
err="$($BIN build --quiet 2>&1)"
assert_true "B8 source_profile in credentials file builds cleanly" "$([[ -z $err ]] && echo 0 || echo 1)"

setup_case "validate_b11_invalid_credential_source"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile assumed]
role_arn = arn:aws:iam::111122223333:role/Foo
credential_source = Bogus
region = eu-west-2
EOF
err="$($BIN build --quiet 2>&1)"
assert_contains "B11 invalid credential_source" "$err" "B11"

setup_case "validate_b9_overlap"
"$BIN" init -y >/dev/null 2>&1
cat >> "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
20-29 = personal
25-35 = other
EOF
err="$("$BIN" doctor 2>&1)"
assert_contains "B9 overlapping ranges" "$err" "B9"

setup_case "validate_b10_strict"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/77-oor.conf" << 'EOF'
[profile oor]
region = eu-west-2
EOF
err="$("$BIN" build --strict --quiet 2>&1)"
rc=$?
assert_exit "B10 --strict prefix outside ranges: exit 3" "3" "$rc"
assert_contains "B10 message present" "$err" "B10"

setup_case "validate_w2_nonstrict"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/77-oor.conf" << 'EOF'
[profile oor]
region = eu-west-2
EOF
err="$("$BIN" build --quiet 2>&1)"
rc=$?
assert_exit "W2 non-strict prefix outside ranges: build exit 0 (warnings don't block)" "0" "$rc"
doctor_err="$("$BIN" doctor 2>&1)"
assert_contains "W2 message present (doctor, which reports advisory rules)" "$doctor_err" "W2"

setup_case "validate_w1_bad_name"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/notnumbered.conf" << 'EOF'
[profile p]
region = eu-west-2
EOF
err="$("$BIN" doctor 2>&1)"
assert_contains "W1 non-standard fragment name" "$err" "W1"

setup_case "validate_w4_unknown_section"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/50-x.conf" << 'EOF'
[widgets something]
foo = bar
EOF
err="$("$BIN" doctor 2>&1)"
assert_contains "W4 unrecognised section type warned" "$err" "W4"

setup_case "validate_strict_no_scheme_is_usage_error"
"$BIN" init -y >/dev/null 2>&1
rm -f "$XDG_CONFIG_HOME/awsconfd/scheme.conf"
"$BIN" build --strict --quiet 2>/dev/null
assert_exit "--strict with no scheme.conf is a usage error (exit 2)" "2" "$?"

# =============================================================================
section "Init"
# =============================================================================

setup_case "init_import_hand_written"
mkdir -p "$(dirname "$AWSCONFD_CONFIG_FILE")"
cat > "$AWSCONFD_CONFIG_FILE" << 'EOF'
[default]
region = us-west-2

[profile handwritten]
region = eu-central-1
EOF
"$BIN" init -y >/dev/null 2>&1
cmp -s "${AWSCONFD_CONFIG_FILE}.awsconfd-backup.1" <(printf '[default]\nregion = us-west-2\n\n[profile handwritten]\nregion = eu-central-1\n') && pass "backup byte-identical to original" || fail "backup byte-identical to original"
assert_true "990-imported.conf created" "$([[ -f "$(dirname "$AWSCONFD_CONFIG_FILE")/config.d/990-imported.conf" ]] && echo 0 || echo 1)"
sections_after=$(grep -c '^\[' "$AWSCONFD_CONFIG_FILE")
assert_eq "rebuilt config has same section count as original" "2" "$sections_after"

setup_case "init_no_import"
mkdir -p "$(dirname "$AWSCONFD_CONFIG_FILE")"
cat > "$AWSCONFD_CONFIG_FILE" << 'EOF'
[default]
region = us-west-2
EOF
"$BIN" init --no-import -y >/dev/null 2>&1
assert_true "backup taken under --no-import" "$([[ -f "${AWSCONFD_CONFIG_FILE}.awsconfd-backup.1" ]] && echo 0 || echo 1)"
assert_true "no 990-imported.conf under --no-import" "$([[ ! -f "$(dirname "$AWSCONFD_CONFIG_FILE")/config.d/990-imported.conf" ]] && echo 0 || echo 1)"

setup_case "init_idempotent"
"$BIN" init -y >/dev/null 2>&1
sum_before=$(cksum < "$CONFIG_D/000-defaults.conf")
"$BIN" init -y >/dev/null 2>&1
sum_after=$(cksum < "$CONFIG_D/000-defaults.conf")
assert_eq "re-running init overwrites nothing in 000-defaults.conf" "$sum_before" "$sum_after"

setup_case "init_backup_numbering"
for i in 1 2 3; do
    mkdir -p "$(dirname "$AWSCONFD_CONFIG_FILE")"
    printf '[profile run%s]\nregion = us-west-2\n' "$i" > "$AWSCONFD_CONFIG_FILE"
    rm -rf "$CONFIG_D"
    "$BIN" init -y >/dev/null 2>&1
done
n=0
for b in "${AWSCONFD_CONFIG_FILE}".awsconfd-backup.*; do [[ -f $b ]] && n=$((n+1)); done
assert_eq "three successive inits produce three numbered backups" "3" "$n"

# =============================================================================
section "Scheme"
# =============================================================================

setup_case "scheme_range_forms"
"$BIN" init -y >/dev/null 2>&1
cat >> "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
2x    = personal
30-39 = customer-a
55    = one-off
EOF
cat > "$CONFIG_D/25-p.conf" << 'EOF'
[profile p25]
region = eu-west-2
EOF
cat > "$CONFIG_D/35-c.conf" << 'EOF'
[profile p35]
region = eu-west-2
EOF
cat > "$CONFIG_D/55-o.conf" << 'EOF'
[profile p55]
region = eu-west-2
EOF
err="$("$BIN" doctor 2>&1)"
if [[ "$err" == *"W2"* ]]; then
    fail "2x / NN-MM / NN range forms all parse without W2 false positives" "$err"
else
    pass "2x / NN-MM / NN range forms all parse without W2 false positives"
fi

setup_case "scheme_range_forms_3digit"
"$BIN" init -y >/dev/null 2>&1
cat >> "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
200-209 = personal
350     = one-off
EOF
cat > "$CONFIG_D/205-p.conf" << 'EOF'
[profile p205]
region = eu-west-2
EOF
cat > "$CONFIG_D/350-o.conf" << 'EOF'
[profile p350]
region = eu-west-2
EOF
err="$($BIN doctor 2>&1)"
if [[ "$err" == *"W2"* ]]; then
    fail "3-digit explicit ranges parse without W2 false positives" "$err"
else
    pass "3-digit explicit ranges parse without W2 false positives"
fi

setup_case "scheme_label_allocation"
"$BIN" init -y >/dev/null 2>&1
cat >> "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
2x = personal
EOF
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
"$BIN" add-profile p1 --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --label personal --yes --non-interactive >/dev/null 2>&1
assert_true "first allocation picks 20" "$([[ -f "$CONFIG_D/20-p1.conf" ]] && echo 0 || echo 1)"
"$BIN" add-profile p2 --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Bar --region eu-west-2 --label personal --yes --non-interactive >/dev/null 2>&1
assert_true "second allocation picks lowest free (21)" "$([[ -f "$CONFIG_D/21-p2.conf" ]] && echo 0 || echo 1)"

setup_case "scheme_label_allocation_3digit"
"$BIN" init -y >/dev/null 2>&1
cat >> "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
200-209 = personal
EOF
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
"$BIN" add-profile p1 --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --label personal --yes --non-interactive >/dev/null 2>&1
assert_true "first 3-digit allocation picks 200" "$([[ -f "$CONFIG_D/200-p1.conf" ]] && echo 0 || echo 1)"
"$BIN" add-profile p2 --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Bar --region eu-west-2 --label personal --yes --non-interactive >/dev/null 2>&1
assert_true "second 3-digit allocation picks 201" "$([[ -f "$CONFIG_D/201-p2.conf" ]] && echo 0 || echo 1)"

setup_case "scheme_auto_register_uncovered_prefix_on_add_profile"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
"$BIN" add-profile personal-admin --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Admin --region eu-west-2 --file 20-personal-admin.conf --yes --non-interactive >/dev/null 2>&1
scheme_now="$(cat "$XDG_CONFIG_HOME/awsconfd/scheme.conf")"
assert_contains "add-profile auto-registers uncovered prefix in scheme.conf" "$scheme_now" "20 = personal"
doctor_err="$($BIN doctor 2>&1)"
if [[ "$doctor_err" == *"W2"* ]]; then
    fail "auto-registered prefix does not trigger W2" "$doctor_err"
else
    pass "auto-registered prefix does not trigger W2"
fi

setup_case "scheme_addsso_allocates_session_range"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
scheme_now="$(cat "$XDG_CONFIG_HOME/awsconfd/scheme.conf")"
assert_contains "add-sso allocates 3-digit range for session" "$scheme_now" "200-209 = personal"
"$BIN" add-sso customer-a --start-url https://d-2.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
scheme_now="$(cat "$XDG_CONFIG_HOME/awsconfd/scheme.conf")"
assert_contains "second add-sso allocates next free 3-digit range" "$scheme_now" "210-219 = customer-a"

# =============================================================================
section "add-sso / add-profile (section-update primitive in practice)"
# =============================================================================

setup_case "addsso_create_and_update"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
out1="$(cat "$CONFIG_D/010-sso.conf")"
assert_contains "add-sso created session" "$out1" "sso_region = eu-west-2"
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region us-east-1 --yes --non-interactive >/dev/null 2>&1
out2="$(cat "$CONFIG_D/010-sso.conf")"
assert_contains "add-sso update changes region" "$out2" "sso_region = us-east-1"
count=$(grep -c '^\[sso-session personal\]' "$CONFIG_D/010-sso.conf")
assert_eq "add-sso update does not duplicate the section" "1" "$count"

setup_case "addsso_normalizes_http_prefix"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url http://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
out_http="$(cat "$CONFIG_D/010-sso.conf")"
assert_contains "add-sso normalizes http prefix" "$out_http" "sso_start_url = https://d-1.awsapps.com/start"

setup_case "addsso_normalizes_missing_https_prefix"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
out_https="$(cat "$CONFIG_D/010-sso.conf")"
assert_contains "add-sso prefixes missing https" "$out_https" "sso_start_url = https://d-1.awsapps.com/start"

setup_case "addsso_normalizes_missing_start_suffix"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
out3="$(cat "$CONFIG_D/010-sso.conf")"
assert_contains "add-sso normalizes missing /start" "$out3" "sso_start_url = https://d-1.awsapps.com/start"

setup_case "addsso_rejects_invalid_normalized_url"
"$BIN" init -y >/dev/null 2>&1
err_invalid="$($BIN add-sso personal --start-url http:// --sso-region eu-west-2 --yes --non-interactive 2>&1 >/dev/null)"
assert_contains "add-sso rejects malformed normalized url" "$err_invalid" "does not look valid after normalization"

setup_case "addprofile_all_types"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
"$BIN" add-profile p-sso --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --file 20-sso.conf --yes --non-interactive >/dev/null 2>&1
assert_exit "sso profile created" "0" "$?"
"$BIN" add-profile p-assume --type assume-role --role-arn arn:aws:iam::444455556666:role/Bar --source-profile p-sso --region us-east-1 --file 30-assume.conf --yes --non-interactive >/dev/null 2>&1
assert_exit "assume-role profile created" "0" "$?"
"$BIN" add-profile p-static --type static --region eu-west-1 --file 40-static.conf --yes --non-interactive >/dev/null 2>&1
assert_exit "static profile created" "0" "$?"
static_out="$(cat "$CONFIG_D/40-static.conf")"
if [[ "$static_out" == *"aws_access_key"* || "$static_out" == *"secret"* ]]; then
    fail "static profile never writes credential keys"
else
    pass "static profile never writes credential keys"
fi
doctor_err="$("$BIN" doctor 2>&1)"
if [[ "$doctor_err" == *"ERROR"* ]]; then
    fail "doctor clean after all profile types added" "$doctor_err"
else
    pass "doctor clean after all profile types added"
fi

setup_case "addprofile_sso_auto_places_by_session_range"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
"$BIN" add-profile p-auto --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --yes --non-interactive >/dev/null 2>&1
assert_true "SSO profile auto-places into session-owned range" "$([[ -f "$CONFIG_D/200-p-auto.conf" ]] && echo 0 || echo 1)"

setup_case "addprofile_sso_out_of_range_override_warns_nonstrict"
"$BIN" init -y >/dev/null 2>&1
warn_out="$($BIN add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive 2>&1 >/dev/null)"
warn_out="$($BIN add-profile p-warn --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --file 020-p-warn.conf --yes --non-interactive 2>&1 >/dev/null)"
assert_contains "out-of-range override warns in non-strict mode" "$warn_out" "outside the declared range"
assert_true "out-of-range override still writes in non-strict mode" "$([[ -f "$CONFIG_D/020-p-warn.conf" ]] && echo 0 || echo 1)"

setup_case "addprofile_sso_out_of_range_override_fails_strict"
"$BIN" init -y >/dev/null 2>&1
cat > "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
[awsconfd]
version = 1
strict  = true

[scheme]
00 = defaults
10 = sso-sessions
200-209 = personal
EOF
"$BIN" add-sso personal --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
strict_err="$($BIN add-profile p-strict --type sso --sso-session personal --sso-account-id 111122223333 --sso-role-name Foo --region eu-west-2 --file 020-p-strict.conf --yes --non-interactive 2>&1 >/dev/null)"
rc=$?
assert_exit "out-of-range override fails in strict mode" "1" "$rc"
assert_contains "strict out-of-range override is explained" "$strict_err" "outside the declared range"

# =============================================================================
section "apply --spec"
# =============================================================================

setup_case "apply_spec_reproduce"
"$BIN" init -y >/dev/null 2>&1
rm -f "$XDG_CONFIG_HOME/awsconfd/scheme.conf"
cat > "${_case_dir}/spec.ini" << 'EOF'
[awsconfd]
version = 1
strict  = false

[awsconfd:scheme]
000     = defaults
010     = sso-sessions
200-209 = personal

[awsconfd:layout]
default                = 000-defaults.conf
sso-session personal   = 010-sso.conf
profile personal-admin = 200-personal-admin.conf

[default]
output = json

[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region    = eu-west-2

[profile personal-admin]
sso_session    = personal
sso_account_id = 111122223333
sso_role_name  = AdministratorAccess
region         = eu-west-2
EOF
"$BIN" apply --spec "${_case_dir}/spec.ini" >/dev/null 2>&1
assert_exit "apply --spec succeeds" "0" "$?"
assert_true "layout-named fragments created" "$([[ -f "$CONFIG_D/200-personal-admin.conf" ]] && echo 0 || echo 1)"
reapply_out="$("$BIN" apply --spec "${_case_dir}/spec.ini" 2>&1)"
assert_contains "re-applying reports SKIP for existing sections" "$reapply_out" "SKIP"

setup_case "apply_spec_legacy_layout_rejected_in_modern_tree"
"$BIN" init -y >/dev/null 2>&1
cat > "${_case_dir}/legacy-layout.spec.ini" << 'EOF'
[awsconfd]
version = 1

[awsconfd:scheme]
00 = defaults
10 = sso-sessions
2x = personal

[awsconfd:layout]
default                = 00-defaults.conf
sso-session personal   = 10-sso.conf
profile personal-admin = 20-personal-admin.conf

[default]
output = json

[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region    = eu-west-2

[profile personal-admin]
sso_session    = personal
sso_account_id = 111122223333
sso_role_name  = AdministratorAccess
region         = eu-west-2
EOF
legacy_err="$($BIN apply --spec "${_case_dir}/legacy-layout.spec.ini" 2>&1 >/dev/null)"
rc=$?
assert_exit "legacy explicit layout is rejected in modern tree" "2" "$rc"
assert_contains "legacy explicit layout rejection is explained" "$legacy_err" "--force-modern-layout"

setup_case "apply_spec_force_modern_layout"
"$BIN" init -y >/dev/null 2>&1
cp "${_case_dir}/../apply_spec_legacy_layout_rejected_in_modern_tree/legacy-layout.spec.ini" "${_case_dir}/legacy-layout.spec.ini" 2>/dev/null || cat > "${_case_dir}/legacy-layout.spec.ini" << 'EOF'
[awsconfd]
version = 1

[awsconfd:scheme]
00 = defaults
10 = sso-sessions
2x = personal

[awsconfd:layout]
default                = 00-defaults.conf
sso-session personal   = 10-sso.conf
profile personal-admin = 20-personal-admin.conf

[default]
output = json

[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region    = eu-west-2

[profile personal-admin]
sso_session    = personal
sso_account_id = 111122223333
sso_role_name  = AdministratorAccess
region         = eu-west-2
EOF
force_out="$($BIN apply --spec "${_case_dir}/legacy-layout.spec.ini" --force-modern-layout 2>&1)"
rc=$?
assert_exit "legacy spec can be modernized explicitly" "0" "$rc"
assert_contains "modernization is logged" "$force_out" "modernized legacy layout"
assert_true "modernized default fragment created" "$([[ -f "$CONFIG_D/000-defaults.conf" ]] && echo 0 || echo 1)"
assert_true "modernized SSO profile created in session range" "$([[ -f "$CONFIG_D/200-personal-admin.conf" ]] && echo 0 || echo 1)"

setup_case "apply_spec_stdin"
"$BIN" init -y >/dev/null 2>&1
rm -f "$XDG_CONFIG_HOME/awsconfd/scheme.conf"
cat "${_case_dir}/../apply_spec_reproduce/spec.ini" 2>/dev/null | "$BIN" apply --spec - >/dev/null 2>&1 || {
cat > "${_case_dir}/spec.ini" << 'EOF'
[awsconfd]
version = 1

[awsconfd:layout]
default = 000-defaults.conf

[default]
output = json
EOF
"$BIN" apply --spec - < "${_case_dir}/spec.ini" >/dev/null 2>&1
}
assert_exit "apply --spec - reads stdin" "0" "$?"

# =============================================================================
section "Migrate"
# =============================================================================

setup_case "migrate_dry_run"
mkdir -p "$CONFIG_D" "$XDG_CONFIG_HOME/awsconfd"
cat > "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
[awsconfd]
version = 1
strict  = false

[scheme]
00 = defaults
10 = sso-sessions
2x = personal
30-39 = customer-a
99 = imported
EOF
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
output = json
EOF
cat > "$CONFIG_D/10-sso.conf" << 'EOF'
[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region = eu-west-2
EOF
cat > "$CONFIG_D/20-personal-admin.conf" << 'EOF'
[profile personal-admin]
sso_session = personal
sso_account_id = 111122223333
sso_role_name = AdministratorAccess
region = eu-west-2
EOF
dry_migrate="$($BIN migrate --dry-run 2>&1)"
assert_contains "migrate dry-run reports defaults rename" "$dry_migrate" "RENAME 00-defaults.conf -> 000-defaults.conf"
assert_contains "migrate dry-run reports scheme rewrite" "$dry_migrate" "REWRITE scheme.conf"
assert_true "migrate dry-run leaves legacy defaults in place" "$([[ -f "$CONFIG_D/00-defaults.conf" ]] && echo 0 || echo 1)"
assert_true "migrate dry-run does not create modern defaults" "$([[ ! -f "$CONFIG_D/000-defaults.conf" ]] && echo 0 || echo 1)"

setup_case "migrate_legacy_managed_tree"
mkdir -p "$CONFIG_D" "$XDG_CONFIG_HOME/awsconfd"
cat > "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
[awsconfd]
version = 1
strict  = false

[scheme]
00 = defaults
10 = sso-sessions
2x = personal
30-39 = customer-a
99 = imported
EOF
cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
output = json
EOF
cat > "$CONFIG_D/10-sso.conf" << 'EOF'
[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region = eu-west-2

[sso-session customer-a]
sso_start_url = https://d-2.awsapps.com/start
sso_region = eu-west-2
EOF
cat > "$CONFIG_D/20-personal-admin.conf" << 'EOF'
[profile personal-admin]
sso_session = personal
sso_account_id = 111122223333
sso_role_name = AdministratorAccess
region = eu-west-2
EOF
cat > "$CONFIG_D/21-personal-readonly.conf" << 'EOF'
[profile personal-ro]
sso_session = personal
sso_account_id = 111122223333
sso_role_name = ReadOnlyAccess
region = eu-west-2
EOF
cat > "$CONFIG_D/30-customer-a-audit.conf" << 'EOF'
[profile customer-a-audit]
sso_session = customer-a
sso_account_id = 444455556666
sso_role_name = SecurityAudit
region = eu-west-2
EOF
cat > "$CONFIG_D/99-imported.conf" << 'EOF'
[profile imported]
region = eu-west-2
EOF
migrate_out="$($BIN migrate --yes 2>&1)"
assert_contains "migrate logs defaults rename" "$migrate_out" "00-defaults.conf -> 000-defaults.conf"
assert_true "defaults migrated to 000" "$([[ -f "$CONFIG_D/000-defaults.conf" ]] && echo 0 || echo 1)"
assert_true "sso migrated to 010" "$([[ -f "$CONFIG_D/010-sso.conf" ]] && echo 0 || echo 1)"
assert_true "personal admin migrated into 200-range" "$([[ -f "$CONFIG_D/200-personal-admin.conf" ]] && echo 0 || echo 1)"
assert_true "personal ro migrated into 200-range" "$([[ -f "$CONFIG_D/201-personal-readonly.conf" ]] && echo 0 || echo 1)"
assert_true "customer-a migrated into next range" "$([[ -f "$CONFIG_D/210-customer-a-audit.conf" ]] && echo 0 || echo 1)"
assert_true "imported migrated to 990" "$([[ -f "$CONFIG_D/990-imported.conf" ]] && echo 0 || echo 1)"
assert_true "old managed defaults removed" "$([[ ! -f "$CONFIG_D/00-defaults.conf" ]] && echo 0 || echo 1)"
scheme_now="$(cat "$XDG_CONFIG_HOME/awsconfd/scheme.conf")"
assert_contains "scheme rewritten with modern defaults" "$scheme_now" "000 = defaults"
assert_contains "scheme rewritten with personal range" "$scheme_now" "200-209 = personal"
assert_contains "scheme rewritten with customer-a range" "$scheme_now" "210-219 = customer-a"
doctor_err="$($BIN doctor 2>&1)"
if [[ "$doctor_err" == *"ERROR"* || "$doctor_err" == *"W2"* ]]; then
    fail "migrated managed tree validates cleanly" "$doctor_err"
else
    pass "migrated managed tree validates cleanly"
fi

setup_case "migrate_leaves_unmanaged_oddities"
mkdir -p "$CONFIG_D" "$XDG_CONFIG_HOME/awsconfd"
cat > "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
[awsconfd]
version = 1
strict  = false

[scheme]
00 = defaults
10 = sso-sessions
2x = personal
EOF
cat > "$CONFIG_D/20-personal-admin.conf" << 'EOF'
[profile personal-admin]
sso_session = personal
sso_account_id = 111122223333
sso_role_name = AdministratorAccess
region = eu-west-2
EOF
cat > "$CONFIG_D/77-odd.conf" << 'EOF'
[profile odd]
region = eu-west-2
EOF
"$BIN" migrate --yes >/dev/null 2>&1
assert_true "migrate leaves unmanaged oddity untouched" "$([[ -f "$CONFIG_D/77-odd.conf" ]] && echo 0 || echo 1)"
assert_true "migrate still moves managed profile" "$([[ -f "$CONFIG_D/200-personal-admin.conf" ]] && echo 0 || echo 1)"

# =============================================================================
section "Watch"
# =============================================================================

setup_case "watch_no_init_system"
"$BIN" init -y >/dev/null 2>&1

# Force "no init system" detection regardless of the host's real session
# state. On a machine with a live systemd --user session, XDG_RUNTIME_DIR/
# systemd/private exists and is checked *before* is-system-running, so
# without this the test exercises the real systemd install path against
# the real user manager and fails (unit written under the test's fake
# XDG_CONFIG_HOME is invisible to the already-running manager).
#
# B6.7 names _systemctl/_launchctl as the intended stub points, but those
# only help when the script is sourced; here it's exec'd as a subprocess,
# so a PATH shim is the black-box equivalent.
_fakebin="${_case_dir}/fakebin"
mkdir -p "$_fakebin"
cat > "$_fakebin/systemctl" << 'EOF'
#!/bin/sh
# Stub: always behave like a non-live/offline user session.
echo offline
exit 1
EOF
chmod +x "$_fakebin/systemctl"

out="$(PATH="${_fakebin}:${PATH}" XDG_RUNTIME_DIR="${_case_dir}/no-runtime-dir" "$BIN" watch --install 2>&1)"
rc=$?
assert_exit "watch --install with no systemd/launchd exits 0" "0" "$rc"
assert_contains "watch --install prints Layer-3 recommendation" "$out" "hook"

# A workbench-style layout: <modules>/awsconfd/{snapshots/x/, current -> snapshots/x}.
# The path contains workbench/modules so _managed_by_workbench recognises it.
setup_case "watch_through_current_link"
"$BIN" init -y >/dev/null 2>&1
WB_MOD="${_case_dir}/share/workbench/modules/awsconfd"
mkdir -p "${WB_MOD}/snapshots/x"
cp "$BIN" "${WB_MOD}/snapshots/x/awsconfd"
ln -s snapshots/x "${WB_MOD}/current"

if [[ "$(uname -s)" == "Darwin" ]]; then
    printf '  [SKIP] systemd unit path test: macOS takes the launchd path\n'
else
    _fakebin="${_case_dir}/fakebin"
    mkdir -p "$_fakebin"
    cat > "$_fakebin/systemctl" << 'STUB'
#!/bin/sh
# Stub: answer "running" for the liveness probe, log everything else.
case "$*" in
    "--user is-system-running") echo running ;;
    *) echo "$*" >> "$SYSTEMCTL_LOG" ;;
esac
exit 0
STUB
    chmod +x "$_fakebin/systemctl"
    out="$(PATH="${_fakebin}:${PATH}" SYSTEMCTL_LOG="${_case_dir}/systemctl.log" XDG_RUNTIME_DIR="${_case_dir}/no-runtime-dir" "${WB_MOD}/current/awsconfd" watch --install 2>&1)"
    rc=$?
    assert_exit "watch --install through a current link exits 0" "0" "$rc"
    unit="${XDG_CONFIG_HOME}/systemd/user/awsconfd-build.service"
    if [[ -f $unit ]]; then
        assert_contains "unit ExecStart goes through the current link" "$(cat "$unit")" "ExecStart=${WB_MOD}/current/awsconfd build --quiet"
        case "$(cat "$unit")" in
            *snapshots*) fail "unit does not pin a snapshot path" "$(grep ExecStart "$unit")" ;;
            *) pass "unit does not pin a snapshot path" ;;
        esac
    else
        fail "watch --install wrote awsconfd-build.service" "$out"
    fi
fi

out="$("${WB_MOD}/current/awsconfd" uninstall 2>&1)"
assert_contains "uninstall on a workbench copy points at wb remove" "$out" "wb remove awsconfd"
setup_case "uninstall_standalone_copy"
"$BIN" init -y >/dev/null 2>&1
out="$("$BIN" uninstall 2>&1)"
assert_contains "uninstall on a standalone copy says to rm the binary" "$out" "to remove the binary: rm"

# =============================================================================
section "Status"
# =============================================================================

setup_case "list_profiles_with_credentials_file"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-managed.conf" << 'EOF'
[profile managed]
region = eu-west-2
EOF
mkdir -p "$_case_home/.aws"
cat > "$_case_home/.aws/credentials" << 'EOF'
[legacy-admin]
aws_access_key_id = AKIAEXAMPLE
aws_secret_access_key = secret

[default]
aws_access_key_id = AKIADEFAULT
aws_secret_access_key = secret
EOF
out="$($BIN list profiles --with-credentials-file 2>&1)"
assert_contains "list profiles includes config.d-managed profile" "$out" "managed"
assert_contains "list profiles includes credentials-file profile" "$out" "legacy-admin"
assert_contains "list profiles annotates credentials-file source" "$out" "shared-credentials-file"
if [[ "$out" == *$'default'* ]]; then
    fail "list profiles excludes shared-credentials default entry"
else
    pass "list profiles excludes shared-credentials default entry"
fi

out_porcelain="$($BIN list --porcelain profiles --with-credentials-file 2>&1)"
assert_contains "porcelain list includes credentials-file marker" "$out_porcelain" $'legacy-admin\tshared-credentials-file'

err="$($BIN list fragments --with-credentials-file 2>&1)"; rc=$?
assert_exit "list fragments rejects credentials-file flag" "2" "$rc"
assert_contains "invalid credentials-file flag usage is explained" "$err" "only valid with 'profiles'"

setup_case "status_stale_after_touch"
"$BIN" init -y >/dev/null 2>&1
"$BIN" status --check
assert_exit "status --check current after init" "0" "$?"
sleep 1.1
touch "$CONFIG_D/00-defaults.conf"
"$BIN" status --check
assert_exit "status --check stale after touch" "4" "$?"
sleep 1.1
"$BIN" build --quiet
"$BIN" status --check
assert_exit "status --check current after rebuild" "0" "$?"
sleep 1.1
rm -f "$CONFIG_D/00-defaults.conf"
"$BIN" status --check
assert_exit "status --check stale after fragment deletion (dir mtime)" "4" "$?"

# =============================================================================
section "enable / disable"
# =============================================================================

setup_case "enable_disable_variants"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile a]
region = eu-west-2
EOF
"$BIN" build --quiet >/dev/null 2>&1
"$BIN" disable 20 >/dev/null 2>&1
assert_true "disable resolves bare prefix" "$([[ -f "$CONFIG_D/20-a.conf.disabled" ]] && echo 0 || echo 1)"
"$BIN" enable 20-a.conf.disabled >/dev/null 2>&1
assert_true "enable resolves full disabled filename" "$([[ -f "$CONFIG_D/20-a.conf" ]] && echo 0 || echo 1)"

setup_case "enable_disable_ambiguous_prefix_rejected"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/20-a.conf" << 'EOF'
[profile a]
region = eu-west-2
EOF
cat > "$CONFIG_D/200-b.conf" << 'EOF'
[profile b]
region = eu-west-2
EOF
amb_err="$($BIN disable 20 2>&1 >/dev/null)"
rc=$?
assert_exit "ambiguous shorthand disable fails" "1" "$rc"
assert_contains "ambiguous shorthand disable explains candidates" "$amb_err" "ambiguous"
assert_contains "ambiguous shorthand disable lists 20-a" "$amb_err" "20-a"
assert_contains "ambiguous shorthand disable lists 200-b" "$amb_err" "200-b"

# =============================================================================
section "--dry-run contract: preview or refuse, never write"
# =============================================================================

# Recursive listing plus a checksum of every file under $1. cksum is in POSIX
# and on stock macOS, unlike sha256sum.
tree_snapshot() {
    local root="$1" f
    (
        cd "$root" || exit 1
        find . | LC_ALL=C sort | while IFS= read -r f; do
            if [[ -f $f ]]; then
                printf '%s %s\n' "$f" "$(cksum < "$f")"
            else
                printf '%s\n' "$f"
            fi
        done
    )
}

# Writes the legacy 2-digit tree used by the migrate tests into $CONFIG_D.
# $1 = number of 2x personal fragments (1-3).
make_legacy_tree() {
    local personal_count="${1:-1}"
    mkdir -p "$CONFIG_D" "$XDG_CONFIG_HOME/awsconfd"
    cat > "$XDG_CONFIG_HOME/awsconfd/scheme.conf" << 'EOF'
[awsconfd]
version = 1
strict  = false

[scheme]
00 = defaults
10 = sso-sessions
2x = personal
99 = imported
EOF
    cat > "$CONFIG_D/00-defaults.conf" << 'EOF'
[default]
output = json
EOF
    cat > "$CONFIG_D/10-sso.conf" << 'EOF'
[sso-session personal]
sso_start_url = https://d-1.awsapps.com/start
sso_region = eu-west-2
EOF
    local names=(admin readonly audit) i=0
    while [[ $i -lt $personal_count ]]; do
        cat > "$CONFIG_D/2${i}-personal-${names[$i]}.conf" << EOF
[profile personal-${names[$i]}]
sso_session = personal
sso_account_id = 11112222333${i}
sso_role_name = Role${i}
region = eu-west-2
EOF
        i=$((i + 1))
    done
}

setup_case "dry_run_migrate_writes_nothing"
make_legacy_tree 2
before="$(tree_snapshot "$_case_home")"
out="$("$BIN" migrate --dry-run --yes 2>&1)"; rc=$?
after="$(tree_snapshot "$_case_home")"
assert_exit "migrate --dry-run --yes exits 0" "0" "$rc"
assert_eq "migrate --dry-run --yes changes no file" "$before" "$after"
assert_contains "migrate --dry-run --yes prints RENAME" "$out" "RENAME 00-defaults.conf -> 000-defaults.conf"
assert_contains "migrate --dry-run --yes prints REWRITE scheme.conf" "$out" "REWRITE scheme.conf"
out="$("$BIN" --dry-run migrate 2>&1)"; rc=$?
after="$(tree_snapshot "$_case_home")"
assert_eq "--dry-run before the command changes no file either" "$before" "$after"

setup_case "dry_run_refusals"
"$BIN" init -y >/dev/null 2>&1
before="$(tree_snapshot "$_case_home")"
for refused in "init" "add-sso" "add-profile" "watch --install" "uninstall"; do
    # shellcheck disable=SC2086  # word splitting of the command and its flag is intended
    out="$("$BIN" $refused --dry-run 2>&1)"; rc=$?
    after="$(tree_snapshot "$_case_home")"
    assert_exit "${refused} --dry-run exits 2" "2" "$rc"
    assert_contains "${refused} --dry-run says it is unsupported" "$out" "isn't supported"
    assert_eq "${refused} --dry-run leaves the tree byte-for-byte unchanged" "$before" "$after"
done

setup_case "dry_run_enable_disable"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/200-a.conf" << 'EOF'
[profile a]
region = eu-west-2
EOF
"$BIN" build >/dev/null 2>&1
before="$(tree_snapshot "$_case_home")"
out="$("$BIN" disable 200-a --dry-run 2>&1)"; rc=$?
after="$(tree_snapshot "$_case_home")"
assert_exit "disable --dry-run exits 0" "0" "$rc"
assert_contains "disable --dry-run says would rename" "$out" "would rename 200-a.conf -> 200-a.conf.disabled"
assert_eq "disable --dry-run leaves fragment and ~/.aws/config unchanged" "$before" "$after"
"$BIN" disable 200-a >/dev/null 2>&1
before="$(tree_snapshot "$_case_home")"
out="$("$BIN" enable 200-a --dry-run 2>&1)"; rc=$?
after="$(tree_snapshot "$_case_home")"
assert_exit "enable --dry-run exits 0" "0" "$rc"
assert_contains "enable --dry-run says would rename" "$out" "would rename 200-a.conf.disabled -> 200-a.conf"
assert_eq "enable --dry-run leaves fragment and ~/.aws/config unchanged" "$before" "$after"

setup_case "dry_run_doctor_fix"
"$BIN" init -y >/dev/null 2>&1
printf '[profile nonl]\nregion = eu-west-2' > "$CONFIG_D/200-nonl.conf"
before="$(tree_snapshot "$_case_home")"
out="$("$BIN" doctor --fix --dry-run 2>&1)"; rc=$?
after="$(tree_snapshot "$_case_home")"
assert_exit "doctor --fix --dry-run exits 2" "2" "$rc"
assert_eq "doctor --fix --dry-run changes nothing" "$before" "$after"
"$BIN" doctor --dry-run >/dev/null 2>&1
after="$(tree_snapshot "$_case_home")"
assert_eq "doctor --dry-run (read-only) changes nothing" "$before" "$after"

# =============================================================================
section "migrate numbering inside one range (queued targets count as taken)"
# =============================================================================

setup_case "migrate_three_in_one_range"
make_legacy_tree 3
"$BIN" migrate --yes >/dev/null 2>&1; rc=$?
assert_exit "migrate of a three-file range exits 0" "0" "$rc"
assert_true "20 -> 200" "$([[ -f "$CONFIG_D/200-personal-admin.conf" ]] && echo 0 || echo 1)"
assert_true "21 -> 201" "$([[ -f "$CONFIG_D/201-personal-readonly.conf" ]] && echo 0 || echo 1)"
assert_true "22 -> 202" "$([[ -f "$CONFIG_D/202-personal-audit.conf" ]] && echo 0 || echo 1)"

# =============================================================================
section "no controlling terminal"
# =============================================================================

if command -v setsid >/dev/null 2>&1 && setsid -w true 2>/dev/null; then
    setup_case "no_tty_prompt"
    "$BIN" init -y >/dev/null 2>&1
    out="$(setsid -w "$BIN" add-sso </dev/null 2>&1)"; rc=$?
    assert_exit "add-sso with no terminal and no default exits 2" "2" "$rc"
    assert_contains "add-sso with no terminal explains itself" "$out" "no controlling terminal"
    case "$out" in
        *"unbound variable"*) fail "no terminal does not abort with 'unbound variable'" "$out" ;;
        *) pass "no terminal does not abort with 'unbound variable'" ;;
    esac

    setup_case "no_tty_confirm"
    make_legacy_tree 1
    before="$(tree_snapshot "$_case_home")"
    out="$(setsid -w "$BIN" migrate </dev/null 2>&1)"; rc=$?
    after="$(tree_snapshot "$_case_home")"
    case "$out" in
        *"unbound variable"*) fail "confirm with no terminal does not abort with 'unbound variable'" "$out" ;;
        *) pass "confirm with no terminal does not abort with 'unbound variable'" ;;
    esac
    assert_eq "migrate without --yes and no terminal declines and changes nothing" "$before" "$after"
else
    printf '  [SKIP] no controlling terminal tests: setsid is not available here (stock macOS)\n'
fi

# =============================================================================
section "install.sh flags and PATH handling"
# =============================================================================

INSTALLER="${REPO_DIR}/install.sh"

setup_case "installer_help_and_unknown"
out="$(bash "$INSTALLER" --help 2>&1)"; rc=$?
assert_exit "install.sh --help exits 0" "0" "$rc"
assert_contains "install.sh --help documents --local" "$out" "--local"
assert_contains "install.sh --help documents --modify-path" "$out" "--modify-path"
out="$(INSTALL_DIR="${_case_dir}/bin" bash "$INSTALLER" --bogus 2>&1)"; rc=$?
assert_exit "install.sh unknown flag exits 2" "2" "$rc"
assert_true "install.sh unknown flag installs nothing" "$([[ ! -e "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"

setup_case "installer_local_modify_path"
printf '# test rc\n' > "${_case_home}/.bashrc"
inst_dir="${_case_dir}/bin"
out="$(PATH="/usr/bin:/bin" INSTALL_DIR="$inst_dir" bash "$INSTALLER" --local --modify-path 2>&1)"; rc=$?
assert_exit "install.sh --local --modify-path exits 0" "0" "$rc"
assert_true "install.sh --local installs an executable" "$([[ -x "${inst_dir}/awsconfd" ]] && echo 0 || echo 1)"
assert_contains "install.sh prints the append hint" "$out" 'export PATH="$PATH:'"${inst_dir}"'"'
assert_contains "install.sh --modify-path appends to .bashrc" "$(cat "${_case_home}/.bashrc")" 'export PATH="$PATH:'"${inst_dir}"'"'
case "$(cat "${_case_home}/.bashrc")" in
    *"PATH=\"${inst_dir}:"*) fail "install.sh never prepends to PATH" ;;
    *) pass "install.sh never prepends to PATH" ;;
esac

setup_case "installer_path_exact_match"
inst_dir="${_case_dir}/bin"
# A longer entry that merely contains the install dir as a substring must not
# count as "already on PATH".
out="$(PATH="/usr/bin:/bin:${inst_dir}-extra" INSTALL_DIR="$inst_dir" bash "$INSTALLER" --local 2>&1)"
assert_contains "substring PATH entry does not count as on PATH" "$out" "is not in your PATH"
out="$(PATH="/usr/bin:/bin:${inst_dir}" INSTALL_DIR="$inst_dir" bash "$INSTALLER" --local 2>&1)"
case "$out" in
    *"is not in your PATH"*) fail "exact PATH entry counts as on PATH" ;;
    *) pass "exact PATH entry counts as on PATH" ;;
esac

setup_case "installer_local_requires_checkout"
# Copy only install.sh somewhere with no awsconfd beside it.
mkdir -p "${_case_dir}/lonely"
cp "$INSTALLER" "${_case_dir}/lonely/install.sh"
out="$(INSTALL_DIR="${_case_dir}/bin" bash "${_case_dir}/lonely/install.sh" --local 2>&1)"; rc=$?
assert_exit "install.sh --local without a checkout exits 1" "1" "$rc"
assert_contains "install.sh --local without a checkout explains why" "$out" "--local needs a checkout"

# =============================================================================
section "install.sh remote installs: release resolution, --ref, checksum required"
# =============================================================================

# A fake curl serves a pretend GitHub from $FAKE_ROOT/<ref>/{awsconfd,awsconfd.sha256}
# and a releases/latest answer, and logs every URL it is asked for. No network.
make_fake_github() {
    local root="$1" ref
    shift
    mkdir -p "${root}/bin"
    for ref in "$@"; do
        mkdir -p "${root}/site/${ref}"
        cp "$BIN" "${root}/site/${ref}/awsconfd"
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$BIN" | awk '{print $1 "  awsconfd"}' > "${root}/site/${ref}/awsconfd.sha256"
        else
            shasum -a 256 "$BIN" | awk '{print $1 "  awsconfd"}' > "${root}/site/${ref}/awsconfd.sha256"
        fi
    done
    cat > "${root}/bin/curl" << 'STUB'
#!/bin/bash
# Fake curl: the URL is the last argument.
url="${*: -1}"
url="${url%%\?*}"
printf '%s\n' "$url" >> "$FAKE_LOG"
case "$url" in
    https://api.github.com/repos/*/releases/latest)
        [[ -n ${FAKE_API_FAIL:-} ]] && exit 22
        printf '{\n  "url": "x",\n  "tag_name": "%s",\n  "name": "release"\n}\n' "$FAKE_TAG"
        ;;
    https://github.com/GingerGraham/awsconfd/raw/*)
        rel="${url#https://github.com/GingerGraham/awsconfd/raw/}"
        [[ -f "${FAKE_ROOT}/site/${rel}" ]] || exit 22
        cat "${FAKE_ROOT}/site/${rel}"
        ;;
    *) exit 22 ;;
esac
STUB
    chmod +x "${root}/bin/curl"
}

# install.sh with no awsconfd beside it, so it takes the remote path.
run_remote_install() {
    local case_dir="$1"
    shift
    mkdir -p "${case_dir}/lonely"
    cp "$INSTALLER" "${case_dir}/lonely/install.sh"
    env PATH="${case_dir}/fake/bin:/usr/bin:/bin" HOME="$_case_home" \
        FAKE_ROOT="${case_dir}/fake" FAKE_LOG="${case_dir}/curl.log" \
        INSTALL_DIR="${case_dir}/bin" "$@" 2>&1
}

setup_case "install_remote_default_latest"
make_fake_github "${_case_dir}/fake" v9.9.9 main
out="$(FAKE_TAG=v9.9.9 run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh")"; rc=$?
assert_exit "remote install resolves the latest release and exits 0" "0" "$rc"
assert_contains "remote install says which ref it resolved" "$out" "Installing ref: v9.9.9"
assert_contains "remote install fetched from the release tag" "$(cat "${_case_dir}/curl.log")" "/raw/v9.9.9/awsconfd"
assert_true "remote install put an executable in place" "$([[ -x "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"
case "$(cat "${_case_dir}/curl.log")" in
    *"/raw/main/"*) fail "default install does not read main" ;;
    *) pass "default install does not read main" ;;
esac

setup_case "install_remote_ref_flag"
make_fake_github "${_case_dir}/fake" v9.9.9 main
out="$(FAKE_TAG=v9.9.9 run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh" --ref main)"; rc=$?
assert_exit "--ref main exits 0" "0" "$rc"
assert_contains "--ref main installs main" "$out" "Installing ref: main"
case "$(cat "${_case_dir}/curl.log")" in
    *api.github.com*) fail "--ref skips the releases lookup" ;;
    *) pass "--ref skips the releases lookup" ;;
esac

setup_case "install_remote_ref_env_and_branch"
make_fake_github "${_case_dir}/fake" v1.0.0 dev
out="$(run_remote_install "$_case_dir" env AWSCONFD_REF=v1.0.0 bash "${_case_dir}/lonely/install.sh")"; rc=$?
assert_exit "AWSCONFD_REF exits 0" "0" "$rc"
assert_contains "AWSCONFD_REF selects the ref" "$out" "Installing ref: v1.0.0"
out="$(run_remote_install "$_case_dir" env BRANCH=dev bash "${_case_dir}/lonely/install.sh")"; rc=$?
assert_exit "BRANCH (compat) exits 0" "0" "$rc"
assert_contains "BRANCH still selects the ref" "$out" "Installing ref: dev"

setup_case "install_remote_api_failure"
make_fake_github "${_case_dir}/fake" main
out="$(FAKE_API_FAIL=1 run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh")"; rc=$?
assert_exit "release lookup failure exits 1" "1" "$rc"
assert_contains "release lookup failure hints at AWSCONFD_REF=main" "$out" "AWSCONFD_REF=main"
assert_true "release lookup failure installs nothing" "$([[ ! -e "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"

setup_case "install_remote_missing_checksum"
make_fake_github "${_case_dir}/fake" main
rm -f "${_case_dir}/fake/site/main/awsconfd.sha256"
out="$(run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh" --ref main)"; rc=$?
assert_exit "a missing remote checksum is an error" "1" "$rc"
assert_contains "a missing remote checksum says so" "$out" "awsconfd.sha256"
assert_true "a missing remote checksum installs nothing" "$([[ ! -e "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"

setup_case "install_remote_checksum_mismatch"
make_fake_github "${_case_dir}/fake" main
printf '%064d  awsconfd\n' 0 > "${_case_dir}/fake/site/main/awsconfd.sha256"
out="$(run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh" --ref main)"; rc=$?
assert_exit "a checksum mismatch is an error" "1" "$rc"
assert_contains "a checksum mismatch says so" "$out" "Checksum mismatch"

setup_case "install_remote_non_github_repo"
make_fake_github "${_case_dir}/fake" main
out="$(run_remote_install "$_case_dir" env REPO=https://example.com/me/awsconfd bash "${_case_dir}/lonely/install.sh")"; rc=$?
assert_exit "a non-GitHub REPO without a ref is an error" "1" "$rc"
assert_contains "a non-GitHub REPO asks for AWSCONFD_REF" "$out" "AWSCONFD_REF"

setup_case "install_ref_validation"
out="$(run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh" --ref)"; rc=$?
assert_exit "--ref without a value exits 2" "2" "$rc"
make_fake_github "${_case_dir}/fake" main
out="$(run_remote_install "$_case_dir" bash "${_case_dir}/lonely/install.sh" --ref '../evil')"; rc=$?
assert_exit "a ref with .. is rejected" "1" "$rc"
assert_contains "a bad ref says it is invalid" "$out" "invalid ref"

setup_case "install_local_missing_checksum_still_warns"
inst_dir="${_case_dir}/bin"
mkdir -p "${_case_dir}/clone"
cp "$BIN" "${_case_dir}/clone/awsconfd"
cp "$INSTALLER" "${_case_dir}/clone/install.sh"
out="$(INSTALL_DIR="$inst_dir" bash "${_case_dir}/clone/install.sh" --local 2>&1)"; rc=$?
assert_exit "a local install without a checksum file still works" "0" "$rc"
assert_contains "a local install without a checksum file warns" "$out" "WARNING"

# =============================================================================
section "self-update (plan P6)"
# =============================================================================
# Uses make_fake_github's fake curl: the "release" is this checkout's awsconfd,
# and the installed copy is the same file with a line added, so the two
# differ. Nothing touches the network.

sha_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | awk '{print $1}'
    else
        shasum -a 256 < "$1" | awk '{print $1}'
    fi
}

# Puts an older-looking copy of awsconfd at $1/awsconfd. $2, if given,
# replaces its VERSION.
make_installed_copy() {
    local dir="$1" version="${2:-}"
    mkdir -p "$dir"
    if [[ -n $version ]]; then
        sed "s/^readonly VERSION=\"[0-9.]*\"$/readonly VERSION=\"${version}\"/" "$BIN" > "${dir}/awsconfd"
    else
        cp "$BIN" "${dir}/awsconfd"
    fi
    printf '# an older build\n' >> "${dir}/awsconfd"
    chmod 0755 "${dir}/awsconfd"
}

# run_self_update <awsconfd path> [args...] - runs it against the fake GitHub
# in ${_case_dir}/fake, with FAKE_TAG as the latest release.
run_self_update() {
    env PATH="${_case_dir}/fake/bin:/usr/bin:/bin" \
        FAKE_ROOT="${_case_dir}/fake" FAKE_LOG="${_case_dir}/curl.log" \
        FAKE_TAG="${FAKE_TAG:-v9.9.9}" "$@" 2>&1
}

release_sum="$(sha_of "$BIN")"

setup_case "self_update_latest"
make_fake_github "${_case_dir}/fake" v9.9.9
make_installed_copy "${_case_dir}/bin"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "self-update installs the latest release and exits 0" "0" "$rc"
assert_eq "self-update replaced the file with the release" "$release_sum" "$(sha_of "${_case_dir}/bin/awsconfd")"
assert_true "self-update leaves the file executable" "$([[ -x "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"
assert_contains "self-update says what it installed" "$out" "to v9.9.9"
assert_contains "self-update fetched from the release tag" "$(cat "${_case_dir}/curl.log")" "/raw/v9.9.9/awsconfd"
leftovers="$(find "${_case_dir}/bin" -name '.awsconfd.*' | wc -l | tr -d ' ')"
assert_eq "self-update leaves no staging file behind" "0" "$leftovers"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "a second self-update exits 0" "0" "$rc"
assert_contains "a second self-update says it is up to date" "$out" "already up to date"

setup_case "self_update_check"
make_fake_github "${_case_dir}/fake" v9.9.9
make_installed_copy "${_case_dir}/bin"
before="$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --check)"; rc=$?
assert_exit "self-update --check exits 4 when an update exists" "4" "$rc"
assert_contains "self-update --check says an update is available" "$out" "update available"
assert_contains "self-update --check names the release" "$out" "v9.9.9"
assert_eq "self-update --check changes nothing" "$before" "$(sha_of "${_case_dir}/bin/awsconfd")"
cp "$BIN" "${_case_dir}/bin/awsconfd"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --check)"; rc=$?
assert_exit "self-update --check exits 0 when up to date" "0" "$rc"
assert_contains "self-update --check says up to date" "$out" "up to date"

setup_case "self_update_dry_run"
make_fake_github "${_case_dir}/fake" v9.9.9
make_installed_copy "${_case_dir}/bin"
before="$(tree_snapshot "$_case_dir/bin")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --dry-run)"; rc=$?
assert_exit "self-update --dry-run exits 0" "0" "$rc"
assert_contains "self-update --dry-run says what it would install" "$out" "would replace"
assert_eq "self-update --dry-run leaves the install directory unchanged" "$before" "$(tree_snapshot "$_case_dir/bin")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" --dry-run self-update)"; rc=$?
assert_exit "--dry-run before self-update exits 0 too" "0" "$rc"
assert_eq "--dry-run before self-update changes nothing either" "$before" "$(tree_snapshot "$_case_dir/bin")"

setup_case "self_update_checksum_mismatch"
make_fake_github "${_case_dir}/fake" v9.9.9
printf '%064d  awsconfd\n' 0 > "${_case_dir}/fake/site/v9.9.9/awsconfd.sha256"
make_installed_copy "${_case_dir}/bin"
before="$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "self-update refuses a checksum mismatch with exit 1" "1" "$rc"
assert_contains "self-update says the checksum did not match" "$out" "Checksum mismatch"
assert_eq "a checksum mismatch leaves the installed copy alone" "$before" "$(sha_of "${_case_dir}/bin/awsconfd")"

setup_case "self_update_missing_checksum"
make_fake_github "${_case_dir}/fake" v9.9.9
rm -f "${_case_dir}/fake/site/v9.9.9/awsconfd.sha256"
make_installed_copy "${_case_dir}/bin"
before="$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "self-update refuses a missing checksum with exit 1" "1" "$rc"
assert_contains "self-update names the missing checksum" "$out" "awsconfd.sha256"
assert_eq "a missing checksum leaves the installed copy alone" "$before" "$(sha_of "${_case_dir}/bin/awsconfd")"

setup_case "self_update_not_bash"
make_fake_github "${_case_dir}/fake" v9.9.9
printf '#!/bin/bash\nif then fi (\n' > "${_case_dir}/fake/site/v9.9.9/awsconfd"
sha_of "${_case_dir}/fake/site/v9.9.9/awsconfd" | awk '{print $1 "  awsconfd"}' > "${_case_dir}/fake/site/v9.9.9/awsconfd.sha256"
make_installed_copy "${_case_dir}/bin"
before="$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "self-update refuses a download that bash cannot parse" "1" "$rc"
assert_eq "an unparseable download leaves the installed copy alone" "$before" "$(sha_of "${_case_dir}/bin/awsconfd")"

setup_case "self_update_ref"
make_fake_github "${_case_dir}/fake" v1.0.0
make_installed_copy "${_case_dir}/bin"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --ref v1.0.0)"; rc=$?
assert_exit "self-update --ref installs the named tag" "0" "$rc"
assert_contains "self-update --ref fetched that tag" "$(cat "${_case_dir}/curl.log")" "/raw/v1.0.0/awsconfd"
case "$(cat "${_case_dir}/curl.log")" in
    *api.github.com*) fail "self-update --ref skips the releases lookup" ;;
    *) pass "self-update --ref skips the releases lookup" ;;
esac
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --ref '../evil')"; rc=$?
assert_exit "self-update rejects a ref with .. (exit 2)" "2" "$rc"
assert_contains "self-update says the ref is invalid" "$out" "invalid ref"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --ref)"; rc=$?
assert_exit "self-update --ref without a value exits 2" "2" "$rc"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update --bogus)"; rc=$?
assert_exit "self-update rejects an unknown option with exit 2" "2" "$rc"

setup_case "self_update_api_failure"
make_fake_github "${_case_dir}/fake" v9.9.9
make_installed_copy "${_case_dir}/bin"
out="$(FAKE_API_FAIL=1 run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "a failed release lookup exits 1" "1" "$rc"
assert_contains "a failed release lookup suggests --ref" "$out" "--ref"

setup_case "self_update_never_steps_back"
make_fake_github "${_case_dir}/fake" v1.9.0
make_installed_copy "${_case_dir}/bin" "1.10.0"
before="$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(FAKE_TAG=v1.9.0 run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "a copy newer than the latest release is left alone (exit 0)" "0" "$rc"
assert_contains "self-update says the copy is newer" "$out" "newer than the latest release"
assert_eq "self-update does not step back from 1.10.0 to v1.9.0" "$before" "$(sha_of "${_case_dir}/bin/awsconfd")"
out="$(FAKE_TAG=v1.9.0 run_self_update "${_case_dir}/bin/awsconfd" self-update --check)"; rc=$?
assert_exit "self-update --check on a newer copy exits 0" "0" "$rc"
out="$(FAKE_TAG=v1.9.0 run_self_update "${_case_dir}/bin/awsconfd" self-update --ref v1.9.0)"; rc=$?
assert_exit "--ref installs an older release on request" "0" "$rc"
assert_eq "--ref replaced the newer copy" "$release_sum" "$(sha_of "${_case_dir}/bin/awsconfd")"

setup_case "self_update_workbench_managed"
make_fake_github "${_case_dir}/fake" v9.9.9
wb_dir="${_case_home}/.local/share/workbench/modules/awsconfd/current"
make_installed_copy "$wb_dir"
before="$(sha_of "${wb_dir}/awsconfd")"
out="$(run_self_update "${wb_dir}/awsconfd" self-update)"; rc=$?
assert_exit "self-update on a workbench copy exits 2" "2" "$rc"
assert_contains "self-update on a workbench copy points at wb update" "$out" "wb update awsconfd"
assert_eq "self-update leaves a workbench copy alone" "$before" "$(sha_of "${wb_dir}/awsconfd")"
assert_eq "self-update on a workbench copy downloads nothing" "" "$(cat "${_case_dir}/curl.log" 2>/dev/null)"

setup_case "self_update_refuses_links_and_clones"
make_fake_github "${_case_dir}/fake" v9.9.9
make_installed_copy "${_case_dir}/real"
mkdir -p "${_case_dir}/bin"
ln -s "${_case_dir}/real/awsconfd" "${_case_dir}/bin/awsconfd"
before="$(sha_of "${_case_dir}/real/awsconfd")"
out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
assert_exit "self-update through a symlink exits 1" "1" "$rc"
assert_contains "self-update through a symlink names the link" "$out" "is a link to"
assert_eq "self-update through a symlink changes nothing" "$before" "$(sha_of "${_case_dir}/real/awsconfd")"
assert_true "the symlink is still a symlink" "$([[ -L "${_case_dir}/bin/awsconfd" ]] && echo 0 || echo 1)"
mkdir -p "${_case_dir}/real/.git"
out="$(run_self_update "${_case_dir}/real/awsconfd" self-update)"; rc=$?
assert_exit "self-update in a git checkout exits 1" "1" "$rc"
assert_contains "self-update in a git checkout suggests git pull" "$out" "git pull"
assert_eq "self-update in a git checkout changes nothing" "$before" "$(sha_of "${_case_dir}/real/awsconfd")"

setup_case "self_update_unwritable_dir"
if [[ $(id -u) -eq 0 ]]; then
    printf '  [SKIP] unwritable install directory (running as root)\n'
else
    make_fake_github "${_case_dir}/fake" v9.9.9
    make_installed_copy "${_case_dir}/bin"
    chmod 0555 "${_case_dir}/bin"
    out="$(run_self_update "${_case_dir}/bin/awsconfd" self-update)"; rc=$?
    chmod 0755 "${_case_dir}/bin"
    assert_exit "self-update with no write permission exits 1" "1" "$rc"
    assert_contains "self-update says it has no write permission" "$out" "no write permission"
fi

setup_case "self_update_wget_fallback"
# A PATH with every tool except curl, plus the fake GitHub as wget.
make_fake_github "${_case_dir}/fake" v9.9.9
mkdir -p "${_case_dir}/nocurl"
for tool in /usr/bin/* /bin/*; do
    name="$(basename "$tool")"
    case "$name" in
        curl|wget) continue ;;
    esac
    [[ -e "${_case_dir}/nocurl/${name}" ]] || ln -s "$tool" "${_case_dir}/nocurl/${name}"
done
cp "${_case_dir}/fake/bin/curl" "${_case_dir}/nocurl/wget"
make_installed_copy "${_case_dir}/bin"
out="$(env PATH="${_case_dir}/nocurl" FAKE_ROOT="${_case_dir}/fake" FAKE_LOG="${_case_dir}/curl.log" \
    FAKE_TAG=v9.9.9 "${_case_dir}/bin/awsconfd" self-update 2>&1)"; rc=$?
assert_exit "self-update falls back to wget when there is no curl" "0" "$rc"
assert_eq "the wget download was installed" "$release_sum" "$(sha_of "${_case_dir}/bin/awsconfd")"

setup_case "self_update_shared_block_identical"
# install.sh and awsconfd keep one copy each of the download and verify
# functions; the plan asks for them to stay identical rather than sourced.
extract_shared() {
    sed -n '/^# >>> shared: release download and verify >>>$/,/^# <<< shared: release download and verify <<<$/p' "$1"
}
shared_bin="$(extract_shared "$BIN")"
shared_inst="$(extract_shared "$INSTALLER")"
assert_true "awsconfd has the shared download block" "$([[ -n $shared_bin ]] && echo 0 || echo 1)"
assert_eq "install.sh and awsconfd share an identical download block" "$shared_bin" "$shared_inst"

# =============================================================================
section "tests/fake-aws matches the recorded AWS CLI behaviour (plan P0)"
# =============================================================================
# tests/fake-aws stands in for the AWS CLI so the suite never needs a real
# one. These checks pin it to tests/fixtures/aws-cli-scenarios.golden, the
# transcript recorded from the real CLI (dev/aws-cli-offload-notes.md).

FAKE_AWS="${REPO_DIR}/tests/fake-aws"
SCENARIOS="${REPO_DIR}/tests/aws-cli-scenarios.sh"
GOLDEN="${REPO_DIR}/tests/fixtures/aws-cli-scenarios.golden"

# make_fake_aws_bin <dir> - puts tests/fake-aws on <dir> as `aws`. Later
# phases prepend <dir> to PATH to give awsconfd an AWS CLI.
make_fake_aws_bin() {
    local dir="$1"
    mkdir -p "$dir"
    ln -sf "$FAKE_AWS" "${dir}/aws"
}

setup_case "fake_aws_scenarios"
transcript="$(bash "$SCENARIOS" "$FAKE_AWS" "${_case_dir}/work" 2>&1)"
if [[ "$transcript" == "$(cat "$GOLDEN")" ]]; then
    pass "fake-aws transcript matches the golden transcript from the real CLI"
else
    printf '%s\n' "$transcript" > "${_case_dir}/fake.txt"
    fail "fake-aws transcript matches the golden transcript from the real CLI" \
        "$(diff "$GOLDEN" "${_case_dir}/fake.txt" | head -20)"
fi

# The real CLI check is opt-in: AWS changes edge cases between releases, and
# a developer's installed version shouldn't fail `make test`. Run it with
# AWSCONFD_TEST_REAL_AWS=1 when re-recording or reviewing a new CLI release.
if [[ ${AWSCONFD_TEST_REAL_AWS:-} == "1" ]] && command -v aws >/dev/null 2>&1; then
    setup_case "real_aws_scenarios"
    real_version="$(aws --version 2>&1)"
    transcript="$(bash "$SCENARIOS" "$(command -v aws)" "${_case_dir}/work" 2>&1)"
    if [[ "$transcript" == "$(cat "$GOLDEN")" ]]; then
        pass "real AWS CLI matches the golden transcript (${real_version%% *})"
    else
        printf '%s\n' "$transcript" > "${_case_dir}/real.txt"
        fail "real AWS CLI matches the golden transcript (${real_version%% *})" \
            "$(diff "$GOLDEN" "${_case_dir}/real.txt" | head -20)"
    fi
else
    printf '  [SKIP] real AWS CLI check (set AWSCONFD_TEST_REAL_AWS=1 with aws on PATH)\n'
fi

setup_case "fake_aws_controls"
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
out="$(PATH="${fake_bin}:${PATH}" aws --version)"; rc=$?
assert_exit "fake aws --version exits 0" "0" "$rc"
assert_contains "fake aws --version uses the real CLI's format" "$out" "aws-cli/2.42.7 "
out="$(FAKE_AWS_VERSION=2.30.0 PATH="${fake_bin}:${PATH}" aws --version)"
assert_contains "FAKE_AWS_VERSION sets the reported version" "$out" "aws-cli/2.30.0 "

conf="${_case_dir}/sso.conf"
: > "$conf"
out="$(FAKE_AWS_VERSION=2.34.21 AWS_CONFIG_FILE="$conf" PATH="${fake_bin}:${PATH}" \
    aws configure set sso_region eu-west-2 --sso-session corp 2>&1)"; rc=$?
assert_exit "--sso-session is rejected below 2.34.22, as the real CLI does" "252" "$rc"
assert_contains "--sso-session rejection names the option" "$out" "Unknown options: --sso-session"
assert_eq "--sso-session rejection writes nothing" "" "$(cat "$conf")"
FAKE_AWS_VERSION=2.34.22 AWS_CONFIG_FILE="$conf" PATH="${fake_bin}:${PATH}" \
    aws configure set sso_region eu-west-2 --sso-session corp; rc=$?
assert_exit "--sso-session is accepted from 2.34.22" "0" "$rc"
assert_eq "--sso-session writes the sso-session section" \
    "$(printf '[sso-session corp]\nsso_region = eu-west-2')" "$(cat "$conf")"

log="${_case_dir}/aws.log"
FAKE_AWS_LOG="$log" FAKE_AWS_EXIT=3 AWS_CONFIG_FILE="$conf" PATH="${fake_bin}:${PATH}" \
    aws configure set region "eu west" --profile dev; rc=$?
assert_exit "FAKE_AWS_EXIT sets the exit code" "3" "$rc"
assert_eq "FAKE_AWS_LOG records the call with arguments quoted" \
    "aws configure set region 'eu west' --profile dev" "$(cat "$log")"
assert_eq "FAKE_AWS_EXIT writes nothing" \
    "$(printf '[sso-session corp]\nsso_region = eu-west-2')" "$(cat "$conf")"

# =============================================================================
section "Drift detection (plan P1)"
# =============================================================================
# Drift: the live config was changed outside awsconfd (aws configure set,
# aws login, Granted) since the last build. These tests make the edits by
# hand the way the AWS CLI does: rewrite a value in place, or append.

# set_drift_mode <capture|refuse|overwrite> - the drift setting in
# scheme.conf.
set_drift_mode() {
    local scheme="${XDG_CONFIG_HOME}/awsconfd/scheme.conf"
    awk -v mode="$1" '
        /^drift[ \t]*=/ { next }
        { print }
        /^\[awsconfd\]/ { print "drift = " mode }
    ' "$scheme" > "${_case_dir}/scheme.tmp"
    cat "${_case_dir}/scheme.tmp" > "$scheme"
}

# drift_setup [mode] - init, one profile fragment with a nested block, one
# build. The P1 tests run with drift = refuse, the behaviour they cover.
drift_setup() {
    "$BIN" init -y >/dev/null 2>&1
    set_drift_mode "${1:-refuse}"
    cat > "$CONFIG_D/200-p.conf" << 'FRAG'
[profile p]
region = eu-west-2
s3 =
    max_concurrent_requests = 20
FRAG
    "$BIN" build --quiet >/dev/null 2>&1
}

# live_replace <from> <to> - in-place edit of the live config. Matches at
# the start of a line (after indentation) so commented examples in
# 000-defaults.conf are left alone.
live_replace() {
    local tmp="${_case_dir}/live.tmp"
    sed "s/^\\([[:space:]]*\\)$1/\\1$2/" "$AWSCONFD_CONFIG_FILE" > "$tmp"
    cat "$tmp" > "$AWSCONFD_CONFIG_FILE"
}

# drop_snapshot - simulate an install from before P1: no last-build.conf.
drop_snapshot() {
    local state_dir="${XDG_CONFIG_HOME:?}/awsconfd"
    rm -f "${state_dir}/last-build.conf" "${state_dir}/last-build.target"
}

setup_case "drift_snapshot_saved"
drift_setup
snap="${XDG_CONFIG_HOME}/awsconfd/last-build.conf"
assert_true "build saves last-build.conf" "$([[ -f $snap ]] && echo 0 || echo 1)"
assert_true "last-build.conf matches the built config" "$(cmp -s "$snap" "$AWSCONFD_CONFIG_FILE" && echo 0 || echo 1)"
perms="$(ls -l "$snap" | awk '{print $1}')"
assert_eq "last-build.conf is mode 0600" "-rw-------" "$perms"
"$BIN" status --check
assert_exit "status --check is 0 with no drift" "0" "$?"
out="$("$BIN" status 2>&1)"
assert_contains "status reports no drift" "$out" "drift:             none"

setup_case "drift_key_change"
drift_setup
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift: build exits 5 after a key change" "5" "$rc"
assert_contains "drift report names the changed key" "$out" "key changed:     [profile p] region"
assert_contains "drift report says how to resolve" "$out" "build --force"
assert_eq "drift: the live file is left as edited" "$edited" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_eq "drift: the live file is backed up" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
if [[ "$out" == *"us-east-1"* ]]; then
    fail "drift report doesn't print values"
else
    pass "drift report doesn't print values"
fi
"$BIN" build >/dev/null 2>&1
assert_true "a repeated refused build doesn't add a second identical backup" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.2" ]] && echo 0 || echo 1)"
assert_true "drift backups don't use the hand-written backup name" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-backup.1" ]] && echo 0 || echo 1)"

setup_case "drift_section_added_and_nested_key"
drift_setup
live_replace "max_concurrent_requests = 20" "max_concurrent_requests = 30"
printf '\n[profile added]\nregion = eu-west-1\n' >> "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift: build exits 5 after a new section" "5" "$rc"
assert_contains "drift report names the added section" "$out" "section added:   [profile added]"
assert_contains "drift report names a changed nested key" "$out" "key changed:     [profile p] s3.max_concurrent_requests"

setup_case "drift_section_removed"
drift_setup
awk '/^\[profile p\]/{skip=1; next} /^\[/{skip=0} !skip' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift: build exits 5 after a removed section" "5" "$rc"
assert_contains "drift report names the removed section" "$out" "section removed: [profile p]"

setup_case "drift_key_added"
drift_setup
printf 'login_session = arn:aws:iam::111111111111:user/me\n' >> "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift: build exits 5 after an aws login-style key" "5" "$rc"
assert_contains "drift report names the added key" "$out" "key added:       [profile p] login_session"

setup_case "drift_comment_only"
drift_setup
printf '# a note\n' >> "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift: a comment-only edit still stops the build" "5" "$rc"
assert_contains "drift report says comments or whitespace only" "$out" "comments or whitespace only"

setup_case "drift_force"
drift_setup
built="$(cat "$AWSCONFD_CONFIG_FILE")"
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build --force 2>&1)"; rc=$?
assert_exit "build --force exits 0 on drift" "0" "$rc"
assert_eq "build --force rebuilds from the fragments" "$built" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_eq "build --force backs up the drifted file first" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
assert_contains "build --force says where the backup is" "$out" "awsconfd-drift.1"
"$BIN" status --check
assert_exit "status --check is 0 after build --force" "0" "$?"

setup_case "drift_resolved_by_copying_into_fragment"
drift_setup
live_replace "region = eu-west-2" "region = us-east-1"
sed 's/^region = eu-west-2/region = us-east-1/' "$CONFIG_D/200-p.conf" > "${_case_dir}/frag.tmp"
cat "${_case_dir}/frag.tmp" > "$CONFIG_D/200-p.conf"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "a drifted edit already copied into a fragment builds without --force" "0" "$?"
"$BIN" status --check
assert_exit "status --check is 0 once the fragment holds the edit" "0" "$?"

setup_case "drift_dry_run"
drift_setup
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build --dry-run 2>&1)"; rc=$?
assert_exit "build --dry-run exits 5 on drift" "5" "$rc"
assert_contains "build --dry-run prints the drift report" "$out" "key changed:     [profile p] region"
assert_eq "build --dry-run leaves the live file alone" "$edited" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_true "build --dry-run takes no backup" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" ]] && echo 0 || echo 1)"
out="$("$BIN" build --dry-run --force 2>/dev/null)"; rc=$?
assert_exit "build --dry-run --force exits 0" "0" "$rc"
assert_contains "build --dry-run --force previews the rebuild" "$out" "region = eu-west-2"
assert_eq "build --dry-run --force writes nothing" "$edited" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_true "build --dry-run --force takes no backup" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" ]] && echo 0 || echo 1)"

setup_case "drift_status_doctor"
drift_setup
live_replace "region = eu-west-2" "region = us-east-1"
"$BIN" status --check
assert_exit "status --check returns 5 on drift" "5" "$?"
out="$("$BIN" status 2>&1)"
assert_contains "status shows drift: DETECTED" "$out" "drift:             DETECTED"
assert_contains "status lists the drifted key" "$out" "key changed:     [profile p] region"
out="$("$BIN" doctor 2>&1)"; rc=$?
assert_exit "doctor returns 5 on drift" "5" "$rc"
assert_contains "doctor reports drift as blocking" "$out" "drift detected"

setup_case "drift_refuses_fragment_commands"
drift_setup
cat > "$CONFIG_D/210-q.conf" << 'FRAG'
[profile q]
region = eu-west-2
FRAG
"$BIN" build --quiet >/dev/null 2>&1
live_replace "region = eu-west-2" "region = us-east-1"
frags_before="$(ls "$CONFIG_D")"
"$BIN" disable 210 >/dev/null 2>&1
assert_exit "disable refuses on drift with exit 5" "5" "$?"
"$BIN" add-profile r --type static --region eu-west-2 --non-interactive >/dev/null 2>&1
assert_exit "add-profile refuses on drift with exit 5" "5" "$?"
"$BIN" add-sso corp --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --non-interactive >/dev/null 2>&1
assert_exit "add-sso refuses on drift with exit 5" "5" "$?"
cat > "${_case_dir}/spec.ini" << 'SPEC'
[profile s]
region = eu-west-2
SPEC
"$BIN" apply --spec "${_case_dir}/spec.ini" >/dev/null 2>&1
assert_exit "apply refuses on drift with exit 5" "5" "$?"
"$BIN" migrate --yes >/dev/null 2>&1
assert_exit "migrate refuses on drift with exit 5" "5" "$?"
assert_eq "refused commands change no fragment" "$frags_before" "$(ls "$CONFIG_D")"

setup_case "drift_upgrade_no_snapshot"
drift_setup
drop_snapshot
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "first build after upgrade continues" "0" "$rc"
assert_contains "first build after upgrade says there was no snapshot" "$out" "no build snapshot yet"
assert_eq "first build after upgrade backs up a changed generated file" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
assert_true "first build after upgrade saves the snapshot" \
    "$([[ -f "${XDG_CONFIG_HOME}/awsconfd/last-build.conf" ]] && echo 0 || echo 1)"

setup_case "drift_upgrade_no_snapshot_unchanged"
drift_setup
drop_snapshot
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "no-op build after upgrade exits 0" "0" "$rc"
assert_contains "no-op build after upgrade gives a one-time notice" "$out" "saved a build snapshot"
assert_true "no-op build after upgrade takes no backup" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" ]] && echo 0 || echo 1)"
out="$("$BIN" build 2>&1)"
if [[ "$out" == *"saved a build snapshot"* ]]; then
    fail "the snapshot notice is shown only once"
else
    pass "the snapshot notice is shown only once"
fi

setup_case "drift_no_provenance"
"$BIN" init -y >/dev/null 2>&1
set_drift_mode refuse
cat > "$CONFIG_D/200-p.conf" << 'FRAG'
[profile p]
region = eu-west-2
FRAG
"$BIN" build --no-provenance --quiet >/dev/null 2>&1
"$BIN" build --no-provenance --quiet >/dev/null 2>&1
assert_exit "--no-provenance rebuild is not drift" "0" "$?"
live_replace "region = eu-west-2" "region = us-east-1"
"$BIN" build --no-provenance --quiet >/dev/null 2>&1
assert_exit "--no-provenance build detects drift" "5" "$?"

setup_case "drift_other_config_file"
drift_setup
"$BIN" --config-file "${_case_home}/other-config" --config-dir "$CONFIG_D" build --quiet >/dev/null 2>&1
assert_exit "a build for another --config-file is not drift" "0" "$?"

setup_case "drift_hand_written_file_not_drift"
drift_setup
printf '[profile hand]\nregion = eu-west-1\n' > "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "a file without the banner is not drift" "0" "$?"
assert_true "a file without the banner gets the hand-written backup" \
    "$([[ -f "${AWSCONFD_CONFIG_FILE}.awsconfd-backup.1" ]] && echo 0 || echo 1)"

setup_case "drift_deleted_live_file"
drift_setup
mv "$AWSCONFD_CONFIG_FILE" "${_case_dir}/moved-away"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "a deleted live file is rebuilt, not drift" "0" "$?"

# The hook tests eval the printed bash hook in a child shell, with
# awsconfd on PATH, and call _awsconfd_hook once per simulated prompt.
setup_case "drift_hook_warns_once"
drift_setup
hook_bin="${_case_dir}/bin"
mkdir -p "$hook_bin"
ln -sf "$BIN" "${hook_bin}/awsconfd"
hook_code="$("$BIN" hook bash)"
sleep 1.1
live_replace "region = eu-west-2" "region = us-east-1"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook; echo "--prompt--"; _awsconfd_hook; echo "--prompt--"' 2>&1)"
first="${hook_out%%--prompt--*}"
rest="${hook_out#*--prompt--}"
assert_contains "hook warns at the first prompt after a native edit" "$first" "was changed outside awsconfd"
assert_eq "hook warning is one line" "1" "$(printf '%s' "$first" | grep -c .)"
assert_eq "hook stays silent at the next prompt" $'\n--prompt--' "$rest"
assert_eq "hook leaves the drifted file alone" "region = us-east-1" "$(grep '^region' "$AWSCONFD_CONFIG_FILE")"
sleep 1.1
touch "$CONFIG_D/200-p.conf"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook' 2>&1)"
assert_eq "hook stays silent when a fragment change meets known drift" "" "$hook_out"
sleep 1.1
printf '# another edit\n' >> "$AWSCONFD_CONFIG_FILE"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook' 2>&1)"
assert_contains "hook warns again after a new native edit" "$hook_out" "was changed outside awsconfd"

setup_case "drift_hook_quiet_without_drift"
drift_setup
hook_bin="${_case_dir}/bin"
mkdir -p "$hook_bin"
ln -sf "$BIN" "${hook_bin}/awsconfd"
hook_code="$("$BIN" hook bash)"
sleep 1.1
touch "$AWSCONFD_CONFIG_FILE"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook' 2>&1)"
assert_eq "hook is silent when the live file was only touched" "" "$hook_out"

setup_case "drift_hook_leaves_hand_written_file"
drift_setup
hook_bin="${_case_dir}/bin"
mkdir -p "$hook_bin"
ln -sf "$BIN" "${hook_bin}/awsconfd"
hook_code="$("$BIN" hook bash)"
sleep 1.1
printf '[profile hand]\nregion = eu-west-1\n' > "$AWSCONFD_CONFIG_FILE"
hand="$(cat "$AWSCONFD_CONFIG_FILE")"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook' 2>&1)"
assert_eq "hook is silent when the live file was replaced by a hand-written one" "" "$hook_out"
assert_eq "hook doesn't rebuild over a hand-written replacement" "$hand" "$(cat "$AWSCONFD_CONFIG_FILE")"

# =============================================================================
section "Drift capture (plan P2)"
# =============================================================================
# The default drift mode is capture: build copies edits made outside
# awsconfd into the fragments, then rebuilds. These tests make the edits
# the way native commands do: aws configure set rewrites a value in place,
# aws login adds keys to a profile, aws configure sso appends sections at
# the end of the file with no blank line before them.

# fragment_bytes - every fragment's name and content, for "nothing changed"
# checks.
fragment_bytes() {
    local f
    for f in "$CONFIG_D"/*.conf; do
        printf '== %s\n' "$(basename "$f")"
        cat "$f"
    done
}

no_drift_backup() {
    [[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" ]] && echo 0 || echo 1
}

setup_case "capture_default_mode"
"$BIN" init -y >/dev/null 2>&1
scheme_text="$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
assert_contains "init seeds drift = capture" "$scheme_text" "drift   = capture"
assert_contains "init seeds the captured fragment's prefix" "$scheme_text" "950 = captured"
out="$("$BIN" status 2>&1)"
assert_contains "status shows the drift mode" "$out" "drift mode:        capture"

setup_case "capture_key_change"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: build exits 0 after a key change" "0" "$rc"
assert_contains "capture: build says what it captured" "$out" "captured key:    [profile p] region -> 200-p.conf"
assert_eq "capture: the changed key is written into its fragment, in place" \
    "$(printf '[profile p]\nregion = us-east-1\ns3 =\n    max_concurrent_requests = 20')" "$(cat "$CONFIG_D/200-p.conf")"
assert_eq "capture: the live file is backed up before the rebuild" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
assert_eq "capture: the rebuilt file keeps the edit" "region = us-east-1" "$(grep '^region' "$AWSCONFD_CONFIG_FILE")"
"$BIN" status --check
assert_exit "capture: status --check is 0 afterwards" "0" "$?"

setup_case "capture_aws_login_edit"
drift_setup capture
# aws login adds login_session, and region if it was missing, after the
# last key line of the profile.
printf 'login_session = arn:aws:iam::111111111111:user/me\nregion_hint = x\n' >> "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "capture: build exits 0 after an aws login-style edit" "0" "$?"
assert_eq "capture: added keys go after the last key of the section" \
    "$(printf '[profile p]\nregion = eu-west-2\ns3 =\n    max_concurrent_requests = 20\nlogin_session = arn:aws:iam::111111111111:user/me\nregion_hint = x')" \
    "$(cat "$CONFIG_D/200-p.conf")"

setup_case "capture_aws_configure_sso_edit"
drift_setup capture
printf '[sso-session corp]\nsso_start_url = https://d-1.awsapps.com/start\nsso_region = eu-west-2\nsso_registration_scopes = sso:account:access\n[profile corp-admin]\nsso_session = corp\nsso_account_id = 111111111111\nsso_role_name = Admin\nregion = eu-west-2\n' >> "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: build exits 0 after an aws configure sso-style edit" "0" "$rc"
assert_contains "capture: the sso-session goes to the sso-sessions fragment" "$(cat "$CONFIG_D/010-sso.conf" 2>/dev/null)" "[sso-session corp]"
corp_range="$(grep '= corp$' "${XDG_CONFIG_HOME}/awsconfd/scheme.conf" | awk '{print $1}')"
assert_true "capture: the session gets a profile range in scheme.conf" "$([[ -n $corp_range ]] && echo 0 || echo 1)"
corp_file="$(cd "$CONFIG_D" && ls -- *-corp-admin.conf 2>/dev/null)"
corp_prefix="${corp_file%%-*}"
assert_true "capture: the profile goes to a new fragment in its session's range" \
    "$([[ -n $corp_prefix && $((10#$corp_prefix)) -ge $((10#${corp_range%%-*})) && $((10#$corp_prefix)) -le $((10#${corp_range##*-})) ]] && echo 0 || echo 1)"
assert_eq "capture: the captured profile keeps its keys" \
    "$(printf '[profile corp-admin]\nsso_session = corp\nsso_account_id = 111111111111\nsso_role_name = Admin\nregion = eu-west-2')" \
    "$(cat "$CONFIG_D/${corp_file}" 2>/dev/null)"
"$BIN" doctor >/dev/null 2>&1
assert_exit "capture: doctor passes on the captured tree" "0" "$?"

setup_case "capture_nested_block"
drift_setup capture
live_replace "max_concurrent_requests = 20" "max_concurrent_requests = 30"
printf 'cli_pager =\n' >> "$AWSCONFD_CONFIG_FILE"
printf '[profile n]\nregion = eu-west-1\ns3 =\n    addressing_style = path\n' >> "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "capture: build exits 0 after nested edits" "0" "$?"
assert_eq "capture: a changed nested key is written with its block" \
    "$(printf '[profile p]\nregion = eu-west-2\ns3 =\n    max_concurrent_requests = 30\ncli_pager =')" "$(cat "$CONFIG_D/200-p.conf")"
assert_eq "capture: a new section keeps its nested block" \
    "$(printf '[profile n]\nregion = eu-west-1\ns3 =\n    addressing_style = path')" "$(cat "$CONFIG_D/950-captured.conf" 2>/dev/null)"

setup_case "capture_unplaced_section"
drift_setup capture
printf '[services local]\ns3 =\n    endpoint_url = http://localhost:4566\n[profile plain]\nregion = eu-west-1\n' >> "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "capture: build exits 0 after adding a services section" "0" "$?"
assert_eq "capture: sections with no other home go to 950-captured.conf" \
    "$(printf '[services local]\ns3 =\n    endpoint_url = http://localhost:4566\n\n[profile plain]\nregion = eu-west-1')" \
    "$(cat "$CONFIG_D/950-captured.conf" 2>/dev/null)"

setup_case "capture_registers_captured_label"
drift_setup capture
scheme="${XDG_CONFIG_HOME}/awsconfd/scheme.conf"
grep -v '^950 = captured' "$scheme" > "${_case_dir}/scheme.tmp"
cat "${_case_dir}/scheme.tmp" > "$scheme"
printf '[profile plain]\nregion = eu-west-1\n' >> "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
assert_contains "capture: an older scheme.conf gains 950 = captured" "$(cat "$scheme")" "950 = captured"

setup_case "capture_removal_blocks"
drift_setup capture
printf '[profile q]\nregion = eu-west-2\noutput = json\n' > "$CONFIG_D/210-q.conf"
"$BIN" build --quiet >/dev/null 2>&1
awk '!/^output = json$/' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
before="$(fragment_bytes)"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: a removed key stops the build" "5" "$rc"
assert_contains "capture: the report names the removal and the fix" "$out" "key removed:     [profile q] output  (apply with: awsconfd capture --accept-removals)"
assert_eq "capture: a blocked capture changes no fragment, not even the capturable part" "$before" "$(fragment_bytes)"
assert_eq "capture: a blocked build leaves the live file alone" "$edited" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_eq "capture: a blocked build backs the live file up" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
"$BIN" status --check
assert_exit "capture: status --check is 5 while blocked" "5" "$?"
out="$("$BIN" status 2>&1)"
assert_contains "capture: status says what the next build is waiting on" "$out" "The next build stops until these are decided:"
out="$("$BIN" capture --accept-removals 2>&1)"; rc=$?
assert_exit "capture --accept-removals exits 0" "0" "$rc"
assert_eq "capture --accept-removals removes the key and captures the rest" \
    "$(printf '[profile q]\nregion = us-east-1')" "$(cat "$CONFIG_D/210-q.conf")"
"$BIN" status --check
assert_exit "capture --accept-removals leaves no drift" "0" "$?"

setup_case "capture_section_removed"
drift_setup capture
awk '/^\[profile p\]/{skip=1; next} /^\[/{skip=0} !skip' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: a removed section stops the build" "5" "$rc"
assert_contains "capture: the report names the removed section" "$out" "section removed: [profile p]"
"$BIN" capture --accept-removals >/dev/null 2>&1
assert_exit "capture --accept-removals applies a removed section" "0" "$?"
if grep -q 'profile p' "$CONFIG_D/200-p.conf"; then
    fail "capture --accept-removals deletes the section from its fragment"
else
    pass "capture --accept-removals deletes the section from its fragment"
fi

setup_case "capture_conflict"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
sed 's/^region = eu-west-2/region = ap-south-1/' "$CONFIG_D/200-p.conf" > "${_case_dir}/frag.tmp"
cat "${_case_dir}/frag.tmp" > "$CONFIG_D/200-p.conf"
before="$(fragment_bytes)"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: a section changed in both places stops the build" "5" "$rc"
assert_contains "capture: the report names the conflict" "$out" "conflict:        [profile p] changed in both"
assert_eq "capture: a conflict changes no fragment" "$before" "$(fragment_bytes)"
"$BIN" capture --prefer fragments >/dev/null 2>&1
assert_exit "capture --prefer fragments exits 0" "0" "$?"
assert_eq "capture --prefer fragments keeps the fragment" "$before" "$(fragment_bytes)"
assert_eq "capture --prefer fragments rebuilds from the fragment" "region = ap-south-1" "$(grep '^region' "$AWSCONFD_CONFIG_FILE")"

setup_case "capture_conflict_prefer_live"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
sed 's/^region = eu-west-2/region = ap-south-1/' "$CONFIG_D/200-p.conf" > "${_case_dir}/frag.tmp"
cat "${_case_dir}/frag.tmp" > "$CONFIG_D/200-p.conf"
"$BIN" capture --prefer live >/dev/null 2>&1
assert_exit "capture --prefer live exits 0" "0" "$?"
assert_eq "capture --prefer live takes the live section" \
    "$(printf '[profile p]\nregion = us-east-1\ns3 =\n    max_concurrent_requests = 20')" "$(cat "$CONFIG_D/200-p.conf")"

setup_case "capture_same_change_both_sides"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
sed 's/^region = eu-west-2/region = us-east-1/' "$CONFIG_D/200-p.conf" > "${_case_dir}/frag.tmp"
cat "${_case_dir}/frag.tmp" > "$CONFIG_D/200-p.conf"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "capture: the same change in both places is not a conflict" "0" "$?"

setup_case "capture_credentials_never_captured"
drift_setup capture
printf 'aws_access_key_id = AKIAEXAMPLE\n' >> "$AWSCONFD_CONFIG_FILE"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: a credential key doesn't stop the build" "0" "$rc"
assert_contains "capture: a credential key is reported, not captured" "$out" "not captured:    [profile p] aws_access_key_id is a credential"
if grep -rq 'aws_access_key_id' "$CONFIG_D"; then
    fail "capture: a credential key never reaches a fragment"
else
    pass "capture: a credential key never reaches a fragment"
fi
assert_eq "capture: the backup still holds the credential key" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
if [[ "$out" == *AKIAEXAMPLE* ]]; then
    fail "capture: the credential value isn't printed"
else
    pass "capture: the credential value isn't printed"
fi

setup_case "capture_comment_only"
drift_setup capture
printf '# a note\n' >> "$AWSCONFD_CONFIG_FILE"
before="$(fragment_bytes)"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "capture: a comment-only edit doesn't stop the build" "0" "$rc"
assert_contains "capture: a comment-only edit is reported as nothing to capture" "$out" "had nothing to capture"
assert_eq "capture: a comment-only edit changes no fragment" "$before" "$(fragment_bytes)"
assert_true "capture: a comment-only edit is backed up" "$([[ -f "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" ]] && echo 0 || echo 1)"

setup_case "capture_dry_run"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
printf '[profile plain]\nregion = eu-west-1\n' >> "$AWSCONFD_CONFIG_FILE"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
before="$(fragment_bytes)"
scheme_before="$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
out="$("$BIN" build --dry-run 2>&1)"; rc=$?
assert_exit "build --dry-run exits 0 when capture would succeed" "0" "$rc"
assert_contains "build --dry-run lists what it would capture" "$out" "captured key:    [profile p] region -> 200-p.conf"
out="$("$BIN" capture --dry-run 2>&1)"; rc=$?
assert_exit "capture --dry-run exits 0" "0" "$rc"
assert_contains "capture --dry-run lists the new section" "$out" "captured section: [profile plain] -> 950-captured.conf"
assert_eq "capture dry-runs change no fragment" "$before" "$(fragment_bytes)"
assert_eq "capture dry-runs leave the live file alone" "$edited" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_eq "capture dry-runs leave scheme.conf alone" "$scheme_before" "$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
assert_true "capture dry-runs take no backup" "$(no_drift_backup)"
awk '!/^region = us-east-1$/' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
"$BIN" build --dry-run >/dev/null 2>&1
assert_exit "build --dry-run exits 5 when capture would be blocked" "5" "$?"
assert_true "a blocked dry-run takes no backup" "$(no_drift_backup)"

setup_case "capture_command_basics"
drift_setup capture
out="$("$BIN" capture 2>&1)"; rc=$?
assert_exit "capture with no drift exits 0" "0" "$rc"
assert_contains "capture with no drift says so" "$out" "nothing to capture"
"$BIN" capture --prefer sideways >/dev/null 2>&1
assert_exit "capture --prefer rejects an unknown value" "2" "$?"
"$BIN" capture --bogus >/dev/null 2>&1
assert_exit "capture rejects an unknown option" "2" "$?"

setup_case "capture_refuse_mode_still_captures_on_request"
drift_setup refuse
live_replace "region = eu-west-2" "region = us-east-1"
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "drift = refuse: build still stops" "5" "$?"
"$BIN" capture >/dev/null 2>&1
assert_exit "drift = refuse: an explicit capture works" "0" "$?"
assert_contains "drift = refuse: capture wrote the fragment" "$(cat "$CONFIG_D/200-p.conf")" "region = us-east-1"

setup_case "capture_overwrite_mode"
drift_setup overwrite
built="$(cat "$AWSCONFD_CONFIG_FILE")"
live_replace "region = eu-west-2" "region = us-east-1"
edited="$(cat "$AWSCONFD_CONFIG_FILE")"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "drift = overwrite: build exits 0" "0" "$rc"
assert_eq "drift = overwrite: build rebuilds from the fragments" "$built" "$(cat "$AWSCONFD_CONFIG_FILE")"
assert_eq "drift = overwrite: the edit is backed up" "$edited" "$(cat "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.1" 2>/dev/null)"
assert_contains "drift = overwrite: build says so" "$out" "drift = overwrite"

setup_case "capture_unknown_mode"
drift_setup sideways
live_replace "region = eu-west-2" "region = us-east-1"
out="$("$BIN" build 2>&1)"; rc=$?
assert_exit "an unknown drift mode falls back to capture" "0" "$rc"
assert_contains "an unknown drift mode warns" "$out" "unknown drift = sideways"

setup_case "capture_before_fragment_commands"
drift_setup capture
live_replace "region = eu-west-2" "region = us-east-1"
"$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --non-interactive >/dev/null 2>&1
assert_exit "capture mode: add-profile captures first, then runs" "0" "$?"
assert_contains "capture mode: the edit reached its fragment" "$(cat "$CONFIG_D/200-p.conf")" "region = us-east-1"
assert_contains "capture mode: add-profile wrote its own fragment" "$(cat "$CONFIG_D/220-r.conf" 2>/dev/null)" "[profile r]"
assert_eq "capture mode: the live file keeps the edit" "region = us-east-1" "$(grep -m1 '^region' "$AWSCONFD_CONFIG_FILE")"
awk '/^\[profile r\]/{skip=1; next} /^\[/{skip=0} !skip' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
before="$(fragment_bytes)"
"$BIN" disable 220 >/dev/null 2>&1
assert_exit "capture mode: a removal still makes fragment commands refuse" "5" "$?"
assert_eq "capture mode: the refused command changes no fragment" "$before" "$(fragment_bytes)"

setup_case "capture_staleness"
drift_setup capture
sleep 1.1
live_replace "region = eu-west-2" "region = us-east-1"
out="$("$BIN" status 2>&1)"
assert_contains "status reports a native edit as stale" "$out" "staleness:         STALE"
"$BIN" build --quiet >/dev/null 2>&1
out="$("$BIN" status 2>&1)"
assert_contains "status is up to date after the capture" "$out" "staleness:         up to date"

setup_case "capture_hook_no_tty"
drift_setup capture
hook_bin="${_case_dir}/bin"
mkdir -p "$hook_bin"
ln -sf "$BIN" "${hook_bin}/awsconfd"
hook_code="$("$BIN" hook bash)"
sleep 1.1
printf 'login_session = arn:aws:iam::111111111111:user/me\n' >> "$AWSCONFD_CONFIG_FILE"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook; echo "--prompt--"; _awsconfd_hook' < /dev/null 2>&1)"
first="${hook_out%%--prompt--*}"
assert_contains "hook: a native edit is captured at the next prompt" "$first" "captured 1 edit(s) made outside awsconfd"
assert_eq "hook: the capture message is one line" "1" "$(printf '%s' "$first" | grep -c .)"
assert_eq "hook: the next prompt is silent" "" "${hook_out#*--prompt--}"
assert_contains "hook: the edit reached its fragment" "$(cat "$CONFIG_D/200-p.conf")" "login_session = arn:aws:iam::111111111111:user/me"
sleep 1.1
awk '!/^region = eu-west-2$/' "$AWSCONFD_CONFIG_FILE" > "${_case_dir}/live.tmp"
cat "${_case_dir}/live.tmp" > "$AWSCONFD_CONFIG_FILE"
hook_out="$(PATH="${hook_bin}:${PATH}" bash -c "$hook_code"'
_awsconfd_hook; echo "--prompt--"; _awsconfd_hook' < /dev/null 2>&1)"
first="${hook_out%%--prompt--*}"
assert_contains "hook: a removal warns once instead of capturing" "$first" "was changed outside awsconfd and was not rebuilt"
assert_eq "hook: the removal warning is not repeated" "" "${hook_out#*--prompt--}"

setup_case "capture_no_rebuild_loop"
drift_setup capture
printf 'login_session = arn:aws:iam::111111111111:user/me\n' >> "$AWSCONFD_CONFIG_FILE"
"$BIN" build --quiet >/dev/null 2>&1
reference="${_case_dir}/reference"
sleep 1.1
touch "$reference"
sleep 1.1
# What the watcher does next: the build's own write fires the path unit,
# which runs build again. That build must not write.
"$BIN" build --quiet >/dev/null 2>&1
assert_exit "a build after a capture build exits 0" "0" "$?"
assert_true "a build after a capture build doesn't write the live file" \
    "$([[ ! $AWSCONFD_CONFIG_FILE -nt $reference ]] && echo 0 || echo 1)"
assert_true "a build after a capture build takes no second backup" \
    "$([[ ! -e "${AWSCONFD_CONFIG_FILE}.awsconfd-drift.2" ]] && echo 0 || echo 1)"

setup_case "capture_watch_unit_watches_config"
"$BIN" init -y >/dev/null 2>&1
if [[ "$(uname -s)" == "Darwin" ]]; then
    printf '  [SKIP] systemd path unit test: macOS takes the launchd path\n'
else
    _fakebin="${_case_dir}/fakebin"
    mkdir -p "$_fakebin"
    cat > "$_fakebin/systemctl" << 'STUB'
#!/bin/sh
case "$*" in
    "--user is-system-running") echo running ;;
esac
exit 0
STUB
    chmod +x "$_fakebin/systemctl"
    PATH="${_fakebin}:${PATH}" XDG_RUNTIME_DIR="${_case_dir}/no-runtime-dir" "$BIN" watch --install >/dev/null 2>&1
    path_unit="${XDG_CONFIG_HOME}/systemd/user/awsconfd-build.path"
    assert_contains "the path unit watches the live config file" "$(cat "$path_unit" 2>/dev/null)" "PathChanged=${AWSCONFD_CONFIG_FILE}"
    assert_contains "the path unit still watches config.d" "$(cat "$path_unit" 2>/dev/null)" "PathChanged=${CONFIG_D}"
fi

setup_case "capture_migrate_keeps_drift_setting"
"$BIN" init -y >/dev/null 2>&1
cat > "${XDG_CONFIG_HOME}/awsconfd/scheme.conf" << 'SCHEME'
[awsconfd]
version = 1
strict  = false
drift   = refuse

[scheme]
00 = defaults
10 = sso-sessions
95 = captured
99 = imported
SCHEME
rm -f "$CONFIG_D"/*.conf
printf '[profile plain]\nregion = eu-west-1\n' > "$CONFIG_D/95-captured.conf"
"$BIN" build --quiet >/dev/null 2>&1
"$BIN" migrate --yes >/dev/null 2>&1
assert_exit "migrate exits 0 on a legacy tree with a captured fragment" "0" "$?"
scheme_text="$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
assert_contains "migrate keeps the drift setting" "$scheme_text" "drift   = refuse"
assert_contains "migrate maps the captured label to 950" "$scheme_text" "950 = captured"
assert_true "migrate renames 95-captured.conf to 950-captured.conf" \
    "$([[ -f "$CONFIG_D/950-captured.conf" ]] && echo 0 || echo 1)"

# =============================================================================
section "Key writer: aws configure set with a built-in fallback (plan P3)"
# =============================================================================

# p3_wizard_run - the same wizard session, run once per writer. Ends with
# an update to a hand-edited profile, so in-place edits, comments, nested
# blocks and a key spelled with capitals are covered.
p3_wizard_run() {
    "$BIN" init -y >/dev/null 2>&1
    "$BIN" add-sso corp --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1 || echo "add-sso failed"
    "$BIN" add-sso corp --start-url https://d-1.awsapps.com/start --sso-region us-east-1 --yes --non-interactive >/dev/null 2>&1 || echo "add-sso update failed"
    "$BIN" add-profile dev --type sso --sso-session corp --sso-account-id 111122223333 --sso-role-name Admin \
        --region eu-west-2 --output json --set endpoint_url=https://example.test --set s3.max_concurrent_requests=10 \
        --yes --non-interactive >/dev/null 2>&1 || echo "add-profile dev failed"
    "$BIN" add-profile ops --type assume-role --role-arn arn:aws:iam::444455556666:role/Ops --source-profile dev \
        --region us-east-1 --output json --file 300-ops.conf --yes --non-interactive >/dev/null 2>&1 || echo "add-profile ops failed"
    "$BIN" add-profile tool --type process --credential-process "/usr/bin/tool --json" --region eu-west-1 \
        --output text --file 310-tool.conf --yes --non-interactive >/dev/null 2>&1 || echo "add-profile tool failed"
    "$BIN" add-profile p --type static --region eu-west-2 --output json --file 320-p.conf \
        --yes --non-interactive >/dev/null 2>&1 || echo "add-profile p failed"
    local dev_file="" f
    for f in "$CONFIG_D"/*-dev.conf; do
        dev_file="$f"
    done
    [[ -n $dev_file ]] || { echo "no dev fragment"; return 0; }
    {
        cat << 'FRAG'
# hand-written note
[profile dev]
sso_session = corp
sso_account_id = 111122223333
sso_role_name = Admin
# the region comment stays
Region = eu-west-2
output = json
s3 =
    max_concurrent_requests = 10
endpoint_url = https://example.test
FRAG
    } > "$dev_file"
    "$BIN" add-profile dev --type sso --sso-session corp --sso-account-id 111122223333 --sso-role-name Admin \
        --file "$(basename "$dev_file")" --region us-west-2 --output json --set s3.max_concurrent_requests=50 --set s3.multipart_threshold=64MB \
        --set credential_cache=true --yes --non-interactive >/dev/null 2>&1 || echo "add-profile dev update failed"
}

setup_case "p3_wizard_builtin"
builtin_errors="$(p3_wizard_run)"
assert_eq "built-in writer: every wizard step succeeds" "" "$builtin_errors"
builtin_fragments="$(fragment_bytes)"
builtin_scheme="$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
dev_text="$(cat "$CONFIG_D"/*-dev.conf)"
assert_contains "update keeps a comment line inside the section" "$dev_text" "# the region comment stays"
assert_contains "update keeps a comment line above the section" "$dev_text" "# hand-written note"
assert_contains "update renames a key spelled with capitals instead of adding a duplicate" "$dev_text" "region = us-west-2"
assert_eq "update leaves no Region line behind" "0" "$(grep -c '^Region' "$CONFIG_D"/*-dev.conf)"
assert_contains "update changes a nested key in its block" "$dev_text" "s3 =
    max_concurrent_requests = 50
    multipart_threshold = 64MB"
assert_contains "--set adds a new key to an existing section" "$dev_text" "credential_cache = true"
assert_contains "a profile named like a substring of 'plugins' keeps its profile header" \
    "$(cat "$CONFIG_D/320-p.conf")" "[profile p]"
"$BIN" build >/dev/null 2>&1
assert_exit "built-in writer: the result builds" "0" "$?"

setup_case "p3_wizard_aws"
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
export PATH="${fake_bin}:${PATH}" AWSCONFD_WRITER=auto FAKE_AWS_LOG="${_case_dir}/aws.log"
aws_errors="$(p3_wizard_run)"
aws_fragments="$(fragment_bytes)"
aws_scheme="$(cat "${XDG_CONFIG_HOME}/awsconfd/scheme.conf")"
export PATH="${PATH#"${fake_bin}:"}"
unset FAKE_AWS_LOG
assert_eq "aws configure set: every wizard step succeeds" "" "$aws_errors"
if [[ "$builtin_fragments" == "$aws_fragments" ]]; then
    pass "both writers produce byte-identical fragments"
else
    printf '%s\n' "$builtin_fragments" > "${_case_dir}/builtin.txt"
    printf '%s\n' "$aws_fragments" > "${_case_dir}/aws.txt"
    fail "both writers produce byte-identical fragments" "$(diff "${_case_dir}/builtin.txt" "${_case_dir}/aws.txt" | head -20)"
fi
assert_eq "both writers leave the same scheme.conf" "$builtin_scheme" "$aws_scheme"
aws_log="$(cat "${_case_dir}/aws.log" 2>/dev/null)"
assert_contains "the AWS CLI wrote the sso-session keys" "$aws_log" "aws configure set sso_region us-east-1 --sso-session corp"
assert_contains "the AWS CLI wrote the profile keys" "$aws_log" "aws configure set sso_account_id 111122223333 --profile dev"
assert_contains "the AWS CLI wrote a nested key" "$aws_log" "aws configure set s3.multipart_threshold 64MB --profile dev"
case "$aws_log" in
    *"--profile p"$'\n'*|*"--profile p") fail "a profile named 'p' is not sent to the AWS CLI" ;;
    *) pass "a profile named 'p' is not sent to the AWS CLI" ;;
esac
: > "${_case_dir}/aws.log"
FAKE_AWS_LOG="${_case_dir}/aws.log" AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
    "$BIN" add-sso other --start-url https://d-2.awsapps.com/start --sso-region eu-west-2 --non-interactive >/dev/null 2>&1
assert_eq "the AWS CLI version is checked once per run" "1" "$(grep -c -- '--version' "${_case_dir}/aws.log")"
assert_true "the AWS CLI never creates a credentials file" "$([[ ! -e "$HOME/.aws/credentials" ]] && echo 0 || echo 1)"
export AWSCONFD_WRITER=builtin

setup_case "p3_aws_profile_ignored"
"$BIN" init -y >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
AWS_PROFILE=other AWS_DEFAULT_PROFILE=other AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
    "$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --non-interactive >/dev/null 2>&1
assert_exit "AWS_PROFILE in the environment: add-profile exits 0" "0" "$?"
assert_eq "AWS_PROFILE in the environment does not redirect writes" "[profile r]
region = eu-west-2
output = json" "$(cat "$CONFIG_D/220-r.conf")"

setup_case "p3_credential_keys_refused"
"$BIN" init -y >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
before="$(tree_snapshot "$_case_home")"
for writer in builtin auto; do
    for pair in aws_access_key_id=AKIAEXAMPLE AWS_SECRET_ACCESS_KEY=x aws_session_token=x aws_security_token=x; do
        out="$(AWSCONFD_WRITER=$writer PATH="${fake_bin}:${PATH}" "$BIN" add-profile r --type static --region eu-west-2 \
            --output json --file 220-r.conf --set "$pair" --non-interactive 2>&1)"; rc=$?
        assert_exit "${writer} writer: --set ${pair%%=*} exits 2" "2" "$rc"
    done
    out="$(AWSCONFD_WRITER=$writer PATH="${fake_bin}:${PATH}" "$BIN" add-sso corp --start-url https://d-1.awsapps.com/start \
        --sso-region eu-west-2 --set aws_access_key_id=AKIAEXAMPLE --non-interactive 2>&1)"; rc=$?
    assert_exit "${writer} writer: add-sso --set with a credential key exits 2" "2" "$rc"
    assert_contains "${writer} writer: the refusal says why" "$out" "is a credential"
done
assert_eq "refused credential keys change no file" "$before" "$(tree_snapshot "$_case_home")"

setup_case "p3_set_option_validation"
"$BIN" init -y >/dev/null 2>&1
before="$(tree_snapshot "$_case_home")"
for bad in "region" "region=" "a.b.c=1" "=x" "bad key=1"; do
    "$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --set "$bad" --non-interactive >/dev/null 2>&1
    assert_exit "--set '${bad}' is refused with exit 2" "2" "$?"
done
assert_eq "refused --set values change no file" "$before" "$(tree_snapshot "$_case_home")"
"$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf \
    --set "credential_process=/usr/bin/tool --flag=a" --non-interactive >/dev/null 2>&1
assert_exit "--set keeps everything after the first = in the value" "0" "$?"
assert_contains "--set value with = is written whole" "$(cat "$CONFIG_D/220-r.conf")" "credential_process = /usr/bin/tool --flag=a"

setup_case "p3_old_cli_uses_builtin"
"$BIN" init -y >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
out="$(FAKE_AWS_VERSION=2.34.21 FAKE_AWS_LOG="${_case_dir}/aws.log" AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
    "$BIN" --verbose add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --non-interactive 2>&1)"; rc=$?
assert_exit "AWS CLI 2.34.21: add-profile exits 0" "0" "$rc"
assert_eq "AWS CLI 2.34.21: configure set is never called" "0" "$(grep -c 'configure set' "${_case_dir}/aws.log")"
assert_contains "AWS CLI 2.34.21: --verbose says the built-in writer was used" "$out" "writer: built-in (AWS CLI 2.34.21 is older than 2.34.22)"
assert_contains "AWS CLI 2.34.21: the fragment is written" "$(cat "$CONFIG_D/220-r.conf")" "region = eu-west-2"

setup_case "p3_verbose_names_writer"
"$BIN" init -y >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
out="$(AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" --verbose add-profile r --type static --region eu-west-2 \
    --output json --file 220-r.conf --non-interactive 2>&1)"
assert_contains "--verbose names the AWS CLI writer" "$out" "writer: aws configure set (AWS CLI 2.42.7)"
assert_contains "--verbose says which writer set each key" "$out" "set [profile r] region with aws configure set"
out="$(AWSCONFD_WRITER=builtin "$BIN" --verbose add-profile s --type static --region eu-west-2 \
    --output json --file 230-s.conf --non-interactive 2>&1)"
assert_contains "--verbose names the built-in writer" "$out" "writer: built-in (AWSCONFD_WRITER=builtin)"

setup_case "p3_no_cli_on_path"
"$BIN" init -y >/dev/null 2>&1
if PATH="/usr/bin:/bin" command -v aws >/dev/null 2>&1; then
    printf '  [SKIP] no-AWS-CLI check (aws is in /usr/bin or /bin here)\n'
else
    out="$(AWSCONFD_WRITER=auto PATH="/usr/bin:/bin" "$BIN" --verbose add-profile r --type static --region eu-west-2 \
        --output json --file 220-r.conf --non-interactive 2>&1)"; rc=$?
    assert_exit "no AWS CLI: add-profile exits 0" "0" "$rc"
    assert_contains "no AWS CLI: --verbose says why the built-in writer is used" "$out" "writer: built-in (the AWS CLI is not on PATH)"
fi

setup_case "p3_writer_setting"
"$BIN" init -y >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
before="$(tree_snapshot "$_case_home")"
out="$(AWSCONFD_WRITER=sideways "$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --non-interactive 2>&1)"; rc=$?
assert_exit "AWSCONFD_WRITER with an unknown value exits 2" "2" "$rc"
assert_contains "AWSCONFD_WRITER with an unknown value says what is allowed" "$out" "auto, aws or builtin"
out="$(FAKE_AWS_VERSION=2.30.0 AWSCONFD_WRITER=aws PATH="${fake_bin}:${PATH}" "$BIN" add-profile r --type static \
    --region eu-west-2 --output json --file 220-r.conf --non-interactive 2>&1)"; rc=$?
assert_exit "AWSCONFD_WRITER=aws with an old CLI exits 1" "1" "$rc"
assert_contains "AWSCONFD_WRITER=aws with an old CLI names the minimum" "$out" "needs AWS CLI 2.34.22 or later"
assert_eq "a refused writer setting changes no file" "$before" "$(tree_snapshot "$_case_home")"

setup_case "p3_cli_failure_stops"
"$BIN" init -y >/dev/null 2>&1
"$BIN" add-profile r --type static --region eu-west-2 --output json --file 220-r.conf --non-interactive >/dev/null 2>&1
fake_bin="${_case_dir}/bin"
mkdir -p "$fake_bin"
cat > "${fake_bin}/aws" << SCRIPT
#!/bin/bash
if [[ \${1:-} == "--version" ]]; then
    exec "$FAKE_AWS" --version
fi
printf '\naws: [ERROR]: Unable to parse config file: x\n\n' >&2
exit 255
SCRIPT
chmod +x "${fake_bin}/aws"
before="$(tree_snapshot "$_case_home")"
out="$(AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-profile r --type static --region us-east-1 \
    --output json --file 220-r.conf --yes --non-interactive 2>&1)"; rc=$?
assert_exit "a failing aws configure set stops add-profile" "1" "$rc"
assert_contains "the failure names the exit code" "$out" "failed (exit 255); nothing was changed"
assert_contains "the failure shows the CLI's message" "$out" "Unable to parse config file"
assert_eq "a failing aws configure set changes no file" "$before" "$(tree_snapshot "$_case_home")"

# p3_capture_run - a native edit to a plain key and to a nested block, then
# a build that captures them.
p3_capture_run() {
    "$BIN" init -y >/dev/null 2>&1
    set_drift_mode capture
    cat > "$CONFIG_D/200-dev.conf" << 'FRAG'
[profile dev]
region = eu-west-2
s3 =
    max_concurrent_requests = 20
# trailing note
FRAG
    "$BIN" build --quiet >/dev/null 2>&1
    live_replace "region = eu-west-2" "region = us-east-1"
    live_replace "max_concurrent_requests = 20" "max_concurrent_requests = 30"
    local tmp="${_case_dir}/live.tmp"
    awk '{ print } /^\[profile dev\]$/ { print "login_session = arn:aws:iam::111122223333:user/me" }' "$AWSCONFD_CONFIG_FILE" > "$tmp"
    cat "$tmp" > "$AWSCONFD_CONFIG_FILE"
    "$BIN" build --quiet >/dev/null 2>&1 || echo "capture build failed"
}

setup_case "p3_capture_builtin"
capture_errors="$(p3_capture_run)"
assert_eq "built-in writer: capture succeeds" "" "$capture_errors"
builtin_capture="$(cat "$CONFIG_D/200-dev.conf")"
assert_contains "capture writes the changed plain key" "$builtin_capture" "region = us-east-1"
assert_contains "capture copies the changed nested block" "$builtin_capture" "    max_concurrent_requests = 30"
assert_contains "capture adds the new key" "$builtin_capture" "login_session = arn:aws:iam::111122223333:user/me"

setup_case "p3_capture_aws"
fake_bin="${_case_dir}/bin"
make_fake_aws_bin "$fake_bin"
export PATH="${fake_bin}:${PATH}" AWSCONFD_WRITER=auto FAKE_AWS_LOG="${_case_dir}/aws.log"
capture_errors="$(p3_capture_run)"
export PATH="${PATH#"${fake_bin}:"}" AWSCONFD_WRITER=builtin
unset FAKE_AWS_LOG
assert_eq "aws configure set: capture succeeds" "" "$capture_errors"
assert_eq "both writers capture to byte-identical fragments" "$builtin_capture" "$(cat "$CONFIG_D/200-dev.conf")"
aws_log="$(cat "${_case_dir}/aws.log" 2>/dev/null)"
assert_contains "capture sends a plain key change to the AWS CLI" "$aws_log" "aws configure set region us-east-1 --profile dev"
case "$aws_log" in
    *"s3"*) fail "capture copies a nested block itself" ;;
    *) pass "capture copies a nested block itself" ;;
esac

# =============================================================================
section "P4: native AWS CLI wizards"
# =============================================================================
# The native wizards only run on a terminal. util-linux `script` gives the
# command one; where it isn't available (BSD script on macOS) these cases
# are skipped. Answers for awsconfd's own prompts go on script's stdin.

# with_tty <command> [args...] - runs the command on a pseudo-terminal.
with_tty() {
    local cmd="" arg
    for arg in "$@"; do
        cmd="${cmd} $(printf '%q' "$arg")"
    done
    # A prompt nobody answers would hang the suite; give up after 60s.
    if command -v timeout >/dev/null 2>&1; then
        timeout 60 script -qec "$cmd" /dev/null
    else
        script -qec "$cmd" /dev/null
    fi
}

p4_wizard_file() {
    # p4_wizard_file <path> <text> - the text the fake wizard appends.
    printf '%s' "$2" > "$1"
}

if script -qec true /dev/null >/dev/null 2>&1; then
    P4_SESSION_TEXT='
[sso-session corp]
sso_start_url = https://d-1.awsapps.com/start
sso_region = eu-west-2
sso_registration_scopes = sso:account:access
'
    P4_PROFILE_TEXT='
[profile dev]
sso_session = corp
sso_account_id = 111122223333
sso_role_name = Admin
region = eu-west-2
output = json
'

    setup_case "p4_native_add_sso"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    p4_wizard_file "${_case_dir}/wizard" "$P4_SESSION_TEXT"
    out="$(with_tty env FAKE_AWS_LOG="${_case_dir}/aws.log" FAKE_AWS_WIZARD="${_case_dir}/wizard" \
        AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-sso --yes </dev/null 2>&1)"; rc=$?
    assert_exit "native add-sso exits 0" "0" "$rc"
    aws_log="$(cat "${_case_dir}/aws.log" 2>/dev/null)"
    assert_contains "add-sso runs aws configure sso-session" "$aws_log" "aws configure sso-session"
    assert_contains "the wizard gets the terminal" "$aws_log" "wizard stdin: terminal"
    case "$aws_log" in
        *"wizard config: ${AWSCONFD_CONFIG_FILE}"*) fail "the wizard edits a staged copy, not the live config" ;;
        *"wizard config: "*) pass "the wizard edits a staged copy, not the live config" ;;
        *) fail "the wizard edits a staged copy, not the live config" "no wizard call logged" ;;
    esac
    assert_contains "the captured session lands in the sso-sessions fragment" "$(cat "$CONFIG_D"/010-*.conf 2>/dev/null)" "[sso-session corp]"
    assert_contains "the new session gets a profile range, as built-in add-sso gives it" "$(cat "$XDG_CONFIG_HOME/awsconfd/scheme.conf")" "= corp"
    assert_contains "the live config is rebuilt with the session" "$(cat "$AWSCONFD_CONFIG_FILE")" "[sso-session corp]"
    "$BIN" status --check >/dev/null 2>&1
    assert_exit "no drift after the native wizard" "0" "$?"
    assert_true "the wizard never creates a credentials file" "$([[ ! -e "$HOME/.aws/credentials" ]] && echo 0 || echo 1)"

    setup_case "p4_native_add_profile"
    "$BIN" init -y >/dev/null 2>&1
    "$BIN" add-sso corp --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes --non-interactive >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    p4_wizard_file "${_case_dir}/wizard" "$P4_PROFILE_TEXT"
    out="$(with_tty env FAKE_AWS_LOG="${_case_dir}/aws.log" FAKE_AWS_WIZARD="${_case_dir}/wizard" \
        FAKE_AWS_WIZARD_SEEN="${_case_dir}/seen" AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
        "$BIN" add-profile dev --yes </dev/null 2>&1)"; rc=$?
    assert_exit "native add-profile exits 0" "0" "$rc"
    aws_log="$(cat "${_case_dir}/aws.log" 2>/dev/null)"
    assert_contains "add-profile NAME runs aws configure sso --profile NAME" "$aws_log" "aws configure sso --profile dev"
    assert_contains "the wizard sees the existing sso-sessions" "$(cat "${_case_dir}/seen" 2>/dev/null)" "[sso-session corp]"
    corp_range="$(grep '= corp$' "$XDG_CONFIG_HOME/awsconfd/scheme.conf" | cut -d' ' -f1)"
    corp_lo="${corp_range%-*}"
    assert_contains "the profile lands in its session's range" "$(cat "$CONFIG_D/${corp_lo}-dev.conf" 2>/dev/null)" "sso_account_id = 111122223333"
    assert_contains "the report names the fragment" "$out" "[profile dev] -> ${corp_lo}-dev.conf"
    assert_contains "the live config is rebuilt with the profile" "$(cat "$AWSCONFD_CONFIG_FILE")" "[profile dev]"

    setup_case "p4_confirm"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    p4_wizard_file "${_case_dir}/wizard" "$P4_SESSION_TEXT"
    before="$(tree_snapshot "$_case_home")"
    out="$(printf 'n\n' | with_tty env FAKE_AWS_WIZARD="${_case_dir}/wizard" \
        AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-sso 2>&1)"; rc=$?
    assert_exit "answering no to the capture question exits 0" "0" "$rc"
    assert_contains "the capture question shows what would be filed" "$out" "[sso-session corp] -> 010-sso.conf"
    assert_eq "answering no writes nothing" "$before" "$(tree_snapshot "$_case_home")"
    out="$(printf '\n' | with_tty env FAKE_AWS_WIZARD="${_case_dir}/wizard" \
        AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-sso 2>&1)"; rc=$?
    assert_exit "the capture question defaults to yes" "0" "$rc"
    assert_contains "the default answer files the session" "$(cat "$CONFIG_D"/010-*.conf 2>/dev/null)" "[sso-session corp]"

    setup_case "p4_wizard_cancelled"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    before="$(tree_snapshot "$_case_home")"
    out="$(with_tty env FAKE_AWS_WIZARD_EXIT=130 FAKE_AWS_LOG="${_case_dir}/aws.log" \
        AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-sso --yes </dev/null 2>&1)"; rc=$?
    assert_exit "a cancelled wizard passes on its exit code" "130" "$rc"
    assert_contains "a cancelled wizard says nothing was changed" "$out" "nothing was changed"
    assert_eq "a cancelled wizard writes nothing" "$before" "$(tree_snapshot "$_case_home")"
    case "$out" in
        *"sso_start_url:"*) fail "a cancelled wizard does not fall back to the built-in prompts" ;;
        *) pass "a cancelled wizard does not fall back to the built-in prompts" ;;
    esac

    setup_case "p4_wizard_no_change"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    before="$(tree_snapshot "$_case_home")"
    out="$(with_tty env AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" "$BIN" add-sso --yes </dev/null 2>&1)"; rc=$?
    assert_exit "a wizard that changes nothing exits 0" "0" "$rc"
    assert_contains "a wizard that changes nothing says so" "$out" "changed nothing"
    assert_eq "a wizard that changes nothing writes nothing" "$before" "$(tree_snapshot "$_case_home")"

    # The built-in prompts: --builtin, AWSCONFD_WRITER=builtin, an AWS CLI
    # that is too old, value flags, and profile types with no native wizard.
    p4_builtin_sso_answers='corp
https://d-1.awsapps.com/start
eu-west-2

'
    for variant in flag env old; do
        setup_case "p4_builtin_${variant}"
        "$BIN" init -y >/dev/null 2>&1
        fake_bin="${_case_dir}/bin"
        make_fake_aws_bin "$fake_bin"
        p4_wizard_file "${_case_dir}/wizard" "$P4_SESSION_TEXT"
        extra=""; writer=auto; version=2.42.7
        case "$variant" in
            flag) extra="--builtin" ;;
            env) writer=builtin ;;
            old) version=2.30.0 ;;
        esac
        out="$(printf '%s' "$p4_builtin_sso_answers" | with_tty env FAKE_AWS_LOG="${_case_dir}/aws.log" \
            FAKE_AWS_WIZARD="${_case_dir}/wizard" FAKE_AWS_VERSION="$version" AWSCONFD_WRITER="$writer" \
            PATH="${fake_bin}:${PATH}" "$BIN" add-sso ${extra:+"$extra"} 2>&1)"; rc=$?
        assert_exit "built-in prompts (${variant}): add-sso exits 0" "0" "$rc"
        case "$(cat "${_case_dir}/aws.log" 2>/dev/null)" in
            *"configure sso"*) fail "built-in prompts (${variant}): no native wizard runs" ;;
            *) pass "built-in prompts (${variant}): no native wizard runs" ;;
        esac
        assert_contains "built-in prompts (${variant}): the session is written" "$(cat "$CONFIG_D"/010-*.conf 2>/dev/null)" "sso_start_url = https://d-1.awsapps.com/start"
    done

    setup_case "p4_value_flags_builtin"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    with_tty env FAKE_AWS_LOG="${_case_dir}/aws.log" AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
        "$BIN" add-sso corp --start-url https://d-1.awsapps.com/start --sso-region eu-west-2 --yes </dev/null >/dev/null 2>&1
    assert_exit "value flags: add-sso exits 0" "0" "$?"
    aws_log="$(cat "${_case_dir}/aws.log" 2>/dev/null)"
    case "$aws_log" in
        *"configure sso"*) fail "value flags select the built-in path" ;;
        *) pass "value flags select the built-in path" ;;
    esac
    assert_contains "value flags still write through aws configure set" "$aws_log" "aws configure set sso_region eu-west-2 --sso-session corp"

    setup_case "p4_non_sso_type_builtin"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    printf '\neu-west-2\njson\n220\n' | with_tty env FAKE_AWS_LOG="${_case_dir}/aws.log" AWSCONFD_WRITER=auto \
        PATH="${fake_bin}:${PATH}" "$BIN" add-profile r --type static >/dev/null 2>&1
    assert_exit "--type static on a terminal: add-profile exits 0" "0" "$?"
    case "$(cat "${_case_dir}/aws.log" 2>/dev/null)" in
        *"configure sso"*) fail "--type static uses the built-in prompts" ;;
        *) pass "--type static uses the built-in prompts" ;;
    esac
    assert_contains "--type static writes the profile" "$(cat "$CONFIG_D/220-r.conf" 2>/dev/null)" "region = eu-west-2"
else
    printf '  [SKIP] native wizard cases (needs util-linux script for a terminal)\n'
fi

if command -v setsid >/dev/null 2>&1 && setsid -w true 2>/dev/null; then
    setup_case "p4_no_tty_names_flags"
    "$BIN" init -y >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
    out="$(FAKE_AWS_LOG="${_case_dir}/aws.log" AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" \
        setsid -w "$BIN" add-sso </dev/null 2>&1)"; rc=$?
    assert_exit "no terminal: add-sso exits 2" "2" "$rc"
    assert_contains "no terminal: add-sso names its flags" "$out" "--start-url URL --sso-region REGION"
    case "$(cat "${_case_dir}/aws.log" 2>/dev/null)" in
        *"configure sso"*) fail "no terminal: no native wizard runs" ;;
        *) pass "no terminal: no native wizard runs" ;;
    esac
    out="$(AWSCONFD_WRITER=auto PATH="${fake_bin}:${PATH}" setsid -w "$BIN" add-profile dev </dev/null 2>&1)"; rc=$?
    assert_exit "no terminal: add-profile exits 2" "2" "$rc"
    assert_contains "no terminal: add-profile names its flags" "$out" "--sso-account-id ID"
fi

# =============================================================================
section "P5: the AWS CLI reads the built config before it is installed"
# =============================================================================

# p5_setup <case> - init, one profile, a first build (check off), and a fake
# AWS CLI in ${_case_dir}/bin.
p5_setup() {
    setup_case "$1"
    "$BIN" init -y >/dev/null 2>&1
    printf '[profile dev]\nregion = eu-west-2\n' > "$CONFIG_D/200-dev.conf"
    chmod 0600 "$CONFIG_D/200-dev.conf"
    "$BIN" build >/dev/null 2>&1
    fake_bin="${_case_dir}/bin"
    make_fake_aws_bin "$fake_bin"
}

p5_setup "p5_check_passes"
# The AWS CLI writes a name with a space as [profile 'my prof'] and reads
# it back as "my prof"; the check must name it the same way.
printf "[profile ops]\nregion = eu-west-1\n\n[profile 'my prof']\nregion = eu-west-1\n" > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LOG="${_case_dir}/aws.log" PATH="${fake_bin}:${PATH}" \
    "$BIN" --verbose build 2>&1)"; rc=$?
assert_exit "check passes: build exits 0" "0" "$rc"
assert_contains "check passes: the new profile is installed" "$(cat "$AWSCONFD_CONFIG_FILE")" "[profile ops]"
assert_contains "check passes: build ran aws configure list-profiles" "$(cat "${_case_dir}/aws.log" 2>/dev/null)" "aws configure list-profiles"
assert_contains "check passes: --verbose says the profile sets match" "$out" "aws check: the AWS CLI lists the same profiles"

p5_setup "p5_parse_failure_stops_build"
before="$(cat "$AWSCONFD_CONFIG_FILE")"
# The same key twice in one section: awsconfd's rules allow it, the AWS
# CLI's parser does not.
printf '[profile ops]\nregion = eu-west-1\nregion = eu-west-2\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto PATH="${fake_bin}:${PATH}" "$BIN" build 2>&1)"; rc=$?
assert_exit "parser failure: build exits 3" "3" "$rc"
assert_contains "parser failure: says the AWS CLI could not read it" "$out" "the AWS CLI could not read the new config"
assert_contains "parser failure: shows the AWS CLI's message" "$out" "aws: aws: [ERROR]: Unable to parse config file"
assert_contains "parser failure: names the way to skip the check" "$out" "--no-aws-check"
assert_eq "parser failure: the installed config is unchanged" "$before" "$(cat "$AWSCONFD_CONFIG_FILE")"
leftover="$(find "$(dirname "$AWSCONFD_CONFIG_FILE")" -maxdepth 1 -name '.awsconfd.*' | wc -l | tr -d ' ')"
assert_eq "parser failure: no staged file is left behind" "0" "$leftover"

p5_setup "p5_profile_mismatch_stops_build"
before="$(cat "$AWSCONFD_CONFIG_FILE")"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" "$BIN" build 2>&1)"; rc=$?
assert_exit "profile mismatch: build exits 3" "3" "$rc"
printf '[profile a b]\nregion = eu-west-1\n' > "$CONFIG_D/220-ab.conf"
out_ab="$(AWSCONFD_AWS_CHECK=auto PATH="${fake_bin}:${PATH}" "$BIN" build 2>&1)"
assert_contains "profile mismatch: names a profile the AWS CLI ignores" "$out_ab" "only awsconfd sees profile \"a b\""
rm -f "$CONFIG_D/220-ab.conf"
assert_contains "profile mismatch: names the profile only the CLI sees" "$out" "only the AWS CLI sees profile \"ghost\""
assert_eq "profile mismatch: the installed config is unchanged" "$before" "$(cat "$AWSCONFD_CONFIG_FILE")"

out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" "$BIN" build --no-aws-check 2>&1)"; rc=$?
assert_exit "--no-aws-check: build exits 0" "0" "$rc"
assert_contains "--no-aws-check: the config is rebuilt" "$(cat "$AWSCONFD_CONFIG_FILE")" "[profile ops]"

p5_setup "p5_setting_off_and_invalid"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=bogus PATH="${fake_bin}:${PATH}" "$BIN" build 2>&1)"; rc=$?
assert_exit "AWSCONFD_AWS_CHECK=bogus: build exits 2" "2" "$rc"
assert_contains "AWSCONFD_AWS_CHECK=bogus: says which values work" "$out" "AWSCONFD_AWS_CHECK must be auto or off"
AWSCONFD_AWS_CHECK=off FAKE_AWS_LOG="${_case_dir}/aws.log" FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" \
    "$BIN" build >/dev/null 2>&1
assert_exit "AWSCONFD_AWS_CHECK=off: build exits 0" "0" "$?"
if [[ -s "${_case_dir}/aws.log" ]]; then
    fail "AWSCONFD_AWS_CHECK=off: the AWS CLI is not run"
else
    pass "AWSCONFD_AWS_CHECK=off: the AWS CLI is not run"
fi

p5_setup "p5_cli_v1_skipped"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_VERSION=1.36.0 FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" \
    "$BIN" --verbose build 2>&1)"; rc=$?
assert_exit "AWS CLI v1: build exits 0" "0" "$rc"
assert_contains "AWS CLI v1: --verbose says the check was skipped" "$out" "aws check: skipped (AWS CLI 1.36.0 is version 1)"

p5_setup "p5_no_cli_on_path"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
if PATH="/usr/bin:/bin" command -v aws >/dev/null 2>&1; then
    printf '  [SKIP] no-AWS-CLI build (aws is in /usr/bin or /bin here)\n'
else
    out="$(AWSCONFD_AWS_CHECK=auto PATH="/usr/bin:/bin" "$BIN" --verbose build 2>&1)"; rc=$?
    assert_exit "no AWS CLI: build exits 0" "0" "$rc"
    assert_contains "no AWS CLI: --verbose says the check was skipped" "$out" "aws check: skipped (the AWS CLI is not on PATH)"
fi

p5_setup "p5_check_ignores_credentials_and_aws_profile"
mkdir -p "$_case_home/.aws"
printf '[legacy-admin]\naws_access_key_id = AKIAEXAMPLE\naws_secret_access_key = secret\n' > "$_case_home/.aws/credentials"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
AWS_PROFILE=missing AWSCONFD_AWS_CHECK=auto PATH="${fake_bin}:${PATH}" "$BIN" build >/dev/null 2>&1
assert_exit "credentials-file profiles don't count as a mismatch" "0" "$?"

p5_setup "p5_dry_run"
before="$(cat "$AWSCONFD_CONFIG_FILE")"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" "$BIN" build --dry-run 2>&1)"; rc=$?
assert_exit "dry-run, check fails: exits 3" "3" "$rc"
assert_contains "dry-run, check fails: says nothing was written" "$out" "dry-run: build would stop here (exit 3); nothing was written"
assert_eq "dry-run, check fails: the installed config is unchanged" "$before" "$(cat "$AWSCONFD_CONFIG_FILE")"
out="$(AWSCONFD_AWS_CHECK=auto PATH="${fake_bin}:${PATH}" "$BIN" build --dry-run 2>&1)"; rc=$?
assert_exit "dry-run, check passes: exits 0" "0" "$rc"
assert_contains "dry-run, check passes: prints the preview" "$out" "[profile ops]"
assert_eq "dry-run, check passes: the installed config is unchanged" "$before" "$(cat "$AWSCONFD_CONFIG_FILE")"

p5_setup "p5_hook_warns_once"
printf '[profile ops]\nregion = eu-west-1\n' > "$CONFIG_D/210-ops.conf"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" "$BIN" build --quiet --hook 2>&1)"; rc=$?
assert_exit "hook, check fails: exits 3" "3" "$rc"
assert_contains "hook, check fails: one warning that points at build" "$out" "the AWS CLI rejected the rebuilt config"
assert_eq "hook, check fails: exactly one line" "1" "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
out="$(AWSCONFD_AWS_CHECK=auto FAKE_AWS_LOG="${_case_dir}/aws.log" FAKE_AWS_LIST_EXTRA=ghost PATH="${fake_bin}:${PATH}" \
    "$BIN" build --quiet --hook 2>&1)"; rc=$?
assert_exit "hook, same rejected config: still exits 3" "3" "$rc"
assert_eq "hook, same rejected config: prints nothing" "" "$out"
case "$(cat "${_case_dir}/aws.log" 2>/dev/null)" in
    *"list-profiles"*) fail "hook, same rejected config: the AWS CLI is not run again" ;;
    *) pass "hook, same rejected config: the AWS CLI is not run again" ;;
esac
# The hook tries again once the fragments change.
printf '[profile ops2]\nregion = eu-west-1\n' > "$CONFIG_D/220-ops2.conf"
out="$(AWSCONFD_AWS_CHECK=auto PATH="${fake_bin}:${PATH}" "$BIN" build --quiet --hook 2>&1)"; rc=$?
assert_exit "hook, after a fix: the build goes through" "0" "$rc"
assert_contains "hook, after a fix: the new profile is installed" "$(cat "$AWSCONFD_CONFIG_FILE")" "[profile ops]"

# Opt-in: the real AWS CLI agrees with awsconfd on a config that uses every
# section type, a quoted profile name and a nested block.
if [[ ${AWSCONFD_TEST_REAL_AWS:-} == "1" ]] && command -v aws >/dev/null 2>&1; then
    setup_case "p5_real_aws_cli"
    "$BIN" init -y >/dev/null 2>&1
    cat > "$CONFIG_D/200-all.conf" << 'FRAGMENT'
[default]
region = eu-west-2

[sso-session corp]
sso_start_url = https://example.awsapps.com/start
sso_region = eu-west-2
sso_registration_scopes = sso:account:access

[profile dev]
sso_session = corp
sso_account_id = 111122223333
sso_role_name = Admin
s3 =
    max_concurrent_requests = 20

[profile 'my prof']
region = eu-west-1

[services local]
s3 =
  endpoint_url = http://localhost:9000
FRAGMENT
    chmod 0600 "$CONFIG_D/200-all.conf"
    out="$(AWSCONFD_AWS_CHECK=auto "$BIN" build 2>&1)"; rc=$?
    assert_exit "real AWS CLI: reads the built config and agrees on its profiles" "0" "$rc"
else
    printf '  [SKIP] real AWS CLI build check (set AWSCONFD_TEST_REAL_AWS=1 with aws on PATH)\n'
fi

setup_case "p5_login_session_w8"
"$BIN" init -y >/dev/null 2>&1
cat > "$CONFIG_D/200-mixed.conf" << 'FRAGMENT'
[profile mixed]
login_session = arn:aws:iam::111122223333:user/me
role_arn = arn:aws:iam::111122223333:role/r
credential_source = Environment
region = eu-west-2

[profile plain]
login_session = arn:aws:iam::111122223333:user/me
region = eu-west-2
FRAGMENT
out="$("$BIN" doctor 2>&1)"
assert_contains "W8: login_session with role_arn is flagged" "$out" "W8: 200-mixed.conf line 2: profile 'mixed' has login_session and also role_arn"
case "$out" in
    *"profile 'plain' has login_session"*) fail "W8: login_session on its own is not flagged" ;;
    *) pass "W8: login_session on its own is not flagged" ;;
esac
"$BIN" build >/dev/null 2>&1
assert_exit "W8 is advisory: build still exits 0" "0" "$?"

# =============================================================================
printf '\n=== Summary ===\n'
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
if [[ $FAIL -gt 0 ]]; then
    printf 'Failed:\n'
    for n in "${FAILED_NAMES[@]}"; do printf '  - %s\n' "$n"; done
    exit 1
fi
exit 0
