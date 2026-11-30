#!/bin/bash
# tests/check-checksum.sh - fails when awsconfd.sha256 doesn't match awsconfd.
# Fix: run `make hash` and commit the result.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"

# sha256sum on Linux, shasum on stock macOS.
if command -v sha256sum >/dev/null 2>&1; then
    hash_cmd="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    hash_cmd="shasum -a 256"
else
    echo "ERROR: neither sha256sum nor shasum found" >&2
    exit 1
fi

if [[ ! -f "${REPO_DIR}/awsconfd.sha256" ]]; then
    echo "FAIL: awsconfd.sha256 is missing. Run: make hash" >&2
    exit 1
fi

# Compare the hash field only; the filename field may differ in form.
expected="$(awk '{print $1}' "${REPO_DIR}/awsconfd.sha256")"
actual="$($hash_cmd < "${REPO_DIR}/awsconfd" | awk '{print $1}')"

if [[ "$expected" != "$actual" ]]; then
    echo "FAIL: awsconfd.sha256 does not match awsconfd" >&2
    echo "  recorded: ${expected}" >&2
    echo "  actual:   ${actual}" >&2
    echo "  Fix: run 'make hash' and commit awsconfd.sha256" >&2
    exit 1
fi
echo "OK: awsconfd.sha256 matches awsconfd"
