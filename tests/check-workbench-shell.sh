#!/bin/bash
# tests/check-workbench-shell.sh - local stand-in for what workbench's module
# CI checks about shell/*.sh and the installer file, so problems show up
# before a PR. Runs the shell file in bash, and in zsh when it is installed.
# Everything happens under a scratch HOME; nothing touches the real one.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
fail() {
    FAIL=$((FAIL + 1))
    printf '  [FAIL] %s\n' "$1"
    [[ -n ${2:-} ]] && printf '         %s\n' "$2"
}
section() { printf '\n=== %s ===\n' "$1"; }

assert_eq() {
    if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected [$2] got [$3]"; fi
}
assert_contains() {
    if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain [$3], got [$2]"; fi
}
assert_not_contains() {
    if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "did not expect [$3] in [$2]"; fi
}

T="$(mktemp -d "${TMPDIR:-/tmp}/awsconfd-wbshell.XXXXXX")"
trap 'rm -rf "$T"' EXIT

# --- fake workbench module root -------------------------------------------
# <T>/share/workbench/modules/awsconfd/{snapshots/x/, current -> snapshots/x}
MOD="${T}/share/workbench/modules/awsconfd"
mkdir -p "${MOD}/snapshots/x" "${T}/home"
cp "${REPO_DIR}/awsconfd" "${MOD}/snapshots/x/awsconfd"
cp -R "${REPO_DIR}/shell" "${MOD}/snapshots/x/shell"
ln -s snapshots/x "${MOD}/current"
SHELL_FILE="${MOD}/current/shell/awsconfd.sh"
INSTALLER_FILE="${MOD}/current/shell/installers.sh"
FAKE_HOME="${T}/home"

# run_shell <shell> <bare|normal> <script> - runs an interactive shell with no
# rc files and prints its stdout; stderr goes to $T/stderr. Stdin is /dev/null.
run_shell() {
    local shell_name="$1" path_kind="$2" script="$3"
    local shell_bin shell_path
    shell_bin="$(command -v "$shell_name")"
    if [[ $path_kind == "bare" ]]; then
        shell_path="/usr/bin:/bin"
    else
        shell_path="$PATH"
    fi
    if [[ $shell_name == "zsh" ]]; then
        env HOME="$FAKE_HOME" PATH="$shell_path" WORKBENCH_SHELL="$shell_name" \
            "$shell_bin" -f -i -c "$script" </dev/null 2>"${T}/stderr"
    else
        env HOME="$FAKE_HOME" PATH="$shell_path" WORKBENCH_SHELL="$shell_name" \
            "$shell_bin" --norc --noprofile -i -c "$script" </dev/null 2>"${T}/stderr"
    fi
}

# bash -i with no terminal prints job-control warnings that carry a PID;
# normalise them so a baseline run compares equal.
normalised_stderr() {
    sed -E 's/\((-?[0-9]+)\)/(N)/g' "${T}/stderr"
}

count_occurrences() {
    # count_occurrences <needle> <haystack>
    local n=0 rest="$2"
    while [[ $rest == *"$1"* ]]; do
        n=$((n + 1))
        rest="${rest#*"$1"}"
    done
    printf '%s\n' "$n"
}

check_shell() {
    local sh_name="$1"
    section "shell/awsconfd.sh in ${sh_name}"

    local kind baseline_err sourced_err
    for kind in bare normal; do
        run_shell "$sh_name" "$kind" ':' >/dev/null
        baseline_err="$(normalised_stderr)"
        run_shell "$sh_name" "$kind" "source '${SHELL_FILE}'" >/dev/null
        sourced_err="$(normalised_stderr)"
        assert_eq "sourcing adds nothing to stderr (${kind} PATH)" "$baseline_err" "$sourced_err"
    done

    local out
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; awsconfd --version; type awsconfd")"
    assert_contains "awsconfd --version works" "$out" "awsconfd version"
    assert_contains "awsconfd is a function" "$out" "function"

    local registry_var
    if [[ $sh_name == "zsh" ]]; then
        registry_var='${precmd_functions[*]}'
    else
        registry_var='${PROMPT_COMMAND[*]}'
    fi
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; echo \"HOOK=${registry_var}\"")"
    assert_contains "prompt hook is registered" "$out" "_awsconfd_hook"
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; source '${SHELL_FILE}'; echo \"HOOK=${registry_var}\"")"
    assert_eq "sourcing twice registers the hook once" "1" "$(count_occurrences "_awsconfd_hook" "$out")"

    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; _awsconfd_complete 1 awsconfd ''")"
    assert_contains "subcommand completion offers build" "$out" "build"
    assert_contains "subcommand completion offers migrate" "$out" "migrate"

    # Fragment-name completion. disable offers enabled fragments, enable
    # offers disabled ones.
    local cfg="${FAKE_HOME}/.aws/config.d"
    mkdir -p "$cfg"
    : > "${cfg}/200-a.conf"
    : > "${cfg}/201-b.conf.disabled"
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; _awsconfd_complete 2 awsconfd disable ''")"
    assert_eq "disable completes enabled fragments only" "200-a" "$out"
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; _awsconfd_complete 2 awsconfd enable ''")"
    assert_eq "enable completes disabled fragments only" "201-b" "$out"

    rm -f "${cfg}"/*
    out="$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; _awsconfd_complete 2 awsconfd disable ''")"
    assert_eq "empty config.d completes nothing" "" "$out"
    assert_eq "empty config.d prints no error" "$(run_shell "$sh_name" normal ':' >/dev/null; normalised_stderr)" "$(run_shell "$sh_name" normal "source '${SHELL_FILE}'; _awsconfd_complete 2 awsconfd disable ''" >/dev/null; normalised_stderr)"

    # workbench_complete registration, with a stub standing in for core.
    rm -f "${T}/complete.log"
    run_shell "$sh_name" normal "workbench_complete() { printf '%s\\n' \"\$*\" > '${T}/complete.log'; }; source '${SHELL_FILE}'" >/dev/null
    if [[ -f "${T}/complete.log" ]]; then
        assert_eq "registers with workbench_complete" "_awsconfd_complete awsconfd" "$(cat "${T}/complete.log")"
    else
        fail "registers with workbench_complete" "stub was never called"
    fi
}

check_shell bash
if command -v zsh >/dev/null 2>&1; then
    check_shell zsh
else
    printf '\n  [SKIP] zsh tests: zsh is not installed here\n'
fi

# --- installers ------------------------------------------------------------
section "shell/installers.sh (bash)"

# run_installer <home> <function> - runs an installer function with stub log
# helpers, as workbench-core would.
run_installer() {
    local home="$1" fn="$2"
    env HOME="$home" bash -c '
        log_info()  { printf "INFO: %s\n" "$*"; }
        log_warn()  { printf "WARN: %s\n" "$*"; }
        log_error() { printf "ERROR: %s\n" "$*"; }
        source "$1"
        "$2"
    ' _ "$INSTALLER_FILE" "$fn" 2>&1
}

EXPECTED_LINK="${MOD}/current/awsconfd"

H1="${T}/inst1"
mkdir -p "$H1"
run_installer "$H1" install-awsconfd >/dev/null; rc=$?
assert_eq "install into an empty ~/.local/bin exits 0" "0" "$rc"
assert_eq "link goes through current" "$EXPECTED_LINK" "$(readlink "${H1}/.local/bin/awsconfd")"
run_installer "$H1" installed-awsconfd >/dev/null; rc=$?
assert_eq "installed-awsconfd reports 0 after install" "0" "$rc"
run_installer "$H1" install-awsconfd >/dev/null; rc=$?
assert_eq "second install exits 0" "0" "$rc"
assert_eq "second install leaves the link unchanged" "$EXPECTED_LINK" "$(readlink "${H1}/.local/bin/awsconfd")"

H2="${T}/inst2"
mkdir -p "${H2}/.local/bin"
printf 'standalone copy\n' > "${H2}/.local/bin/awsconfd"
run_installer "$H2" install-awsconfd >/dev/null; rc=$?
assert_eq "a regular file is refused (exit 1)" "1" "$rc"
assert_eq "a regular file is left untouched" "standalone copy" "$(cat "${H2}/.local/bin/awsconfd")"
run_installer "$H2" installed-awsconfd >/dev/null; rc=$?
assert_eq "installed-awsconfd reports 1 for a standalone copy" "1" "$rc"

H3="${T}/inst3"
mkdir -p "${H3}/.local/bin"
ln -s /usr/bin/env "${H3}/.local/bin/awsconfd"
run_installer "$H3" install-awsconfd >/dev/null; rc=$?
assert_eq "a foreign symlink is refused (exit 1)" "1" "$rc"
assert_eq "a foreign symlink is left untouched" "/usr/bin/env" "$(readlink "${H3}/.local/bin/awsconfd")"

# --- guards ----------------------------------------------------------------
section "guards over shell/*.sh"

non_comment_lines() {
    # file:line:text for every line that is not a pure comment
    grep -Hn -v '^[[:space:]]*#' "$@" 2>/dev/null
}

hits="$(non_comment_lines "${REPO_DIR}"/shell/*.sh | grep -E ':[0-9]+:[[:space:]]*(cd|ls)[[:space:]]' || true)"
assert_eq "no bare cd or ls (use builtin cd / command ls)" "" "$hits"

hits="$(non_comment_lines "${REPO_DIR}"/shell/*.sh | grep -E ':[0-9]+:[[:space:]]*alias[[:space:]]+[A-Za-z_]' || true)"
assert_eq "no bare alias definitions" "" "$hits"

hits="$(non_comment_lines "${REPO_DIR}"/shell/awsconfd.sh "${REPO_DIR}"/shell/overrides.sh | grep -E 'install-[a-z]' || true)"
assert_eq "no install-* calls outside shell/installers.sh" "" "$hits"

# --- summary ---------------------------------------------------------------
printf '\n=== check-workbench-shell summary ===\n'
printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
