#!/bin/bash
# tests/check-suite.sh - wrapper so workbench's shared module CI, which runs
# every tests/check-*.sh, also runs the full awsconfd suite.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
exec bash "${SCRIPT_DIR}/run-tests.sh"
