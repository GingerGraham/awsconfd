#!/bin/bash
# tests/check-agent-docs.sh - .github/copilot-instructions.md is a maintained
# copy of AGENTS.md behind a short preface comment. Fail when they drift, and
# when CLAUDE.md stops pointing at AGENTS.md.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd "${SCRIPT_DIR}/.." && pwd -P)"
copy="${REPO_DIR}/.github/copilot-instructions.md"
rc=0

# The copy is: an HTML comment preface (ending in a line "-->"), a blank
# line, then AGENTS.md verbatim.
body="$(awk 'found { print } /^-->$/ { found = 1 }' "$copy" | tail -n +2)"
if [[ "$body" != "$(cat "${REPO_DIR}/AGENTS.md")" ]]; then
    echo "FAIL: .github/copilot-instructions.md differs from AGENTS.md" >&2
    echo "  Keep the preface comment and refresh the rest from AGENTS.md." >&2
    rc=1
fi

if ! grep -q '^@AGENTS.md$' "${REPO_DIR}/CLAUDE.md"; then
    echo "FAIL: CLAUDE.md must import @AGENTS.md" >&2
    rc=1
fi

[[ $rc -eq 0 ]] && echo "OK: agent instructions are in sync"
exit $rc
