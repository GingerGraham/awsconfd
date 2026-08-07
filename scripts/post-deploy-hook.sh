#!/usr/bin/env bash
# scripts/post-deploy-hook.sh — dotfiles sync-external post_deploy hook.
# Invoked as `bash scripts/post-deploy-hook.sh` from the clone root by the
# dotfiles external-sync engine. Contract: docs/sync-manifest-spec.md in the
# dotfiles repo (§Hook contract). Must be idempotent, non-interactive, and
# own its own path logic.
set -uo pipefail

if [[ "${EXTERNAL_SYNC_OS:-}" != "linux" && "${EXTERNAL_SYNC_OS:-}" != "macos" ]]; then
    echo "unrecognised EXTERNAL_SYNC_OS='${EXTERNAL_SYNC_OS:-}' — nothing to do"
    exit 0
fi

# Don't rely on PATH — the hook runs in a bare shell, and the deploy step's
# dest is known exactly (see this repo's .dotfiles-sync.yml).
target="${HOME}/.local/bin/awsconfd"
if [[ ! -x "${target}" ]]; then
    echo "${target} not found or not executable — skipping watcher bootstrap"
    exit 0
fi

echo "bootstrapping awsconfd watcher (reason: ${EXTERNAL_SYNC_REASON:-unknown})"
"${target}" watch --install
exit 0
