#!/bin/bash
# tests/check-shellcheck.sh - lint the root awsconfd script, install.sh,
# scripts/*.sh and the fake AWS CLI test tools at -S warning. The shared
# module CI only lints shell/**/*.sh, which doesn't cover these.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"

if ! command -v shellcheck >/dev/null 2>&1; then
    echo "SKIP: shellcheck not installed"
    exit 0
fi

cd "$REPO_DIR" || exit 1
shellcheck -s bash -S warning awsconfd install.sh scripts/*.sh tests/fake-aws tests/aws-cli-scenarios.sh
