#!/bin/bash
# awsconfd install script
# Safely downloads awsconfd, verifies checksum, and installs to ~/.local/bin

set -euo pipefail

readonly INSTALLER_VERSION="1.1.0"
REPO="${REPO:-https://github.com/GingerGraham/awsconfd}"
BRANCH="${BRANCH:-main}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/.local/bin}"
MODIFY_PATH="${MODIFY_PATH:-0}"
REQUIRE_LOCAL=0
# Global so the EXIT trap can still see it after main() has returned.
tmpdir=""

# Detect which hash tool to use
if command -v sha256sum >/dev/null 2>&1; then
    hash_cmd="sha256sum"
elif command -v shasum >/dev/null 2>&1; then
    hash_cmd="shasum -a 256"
else
    echo "ERROR: Neither sha256sum nor shasum found. Cannot verify checksum." >&2
    exit 1
fi

usage() {
    cat <<'USAGE'
Usage: install.sh [--local] [--modify-path] [-h|--help]

  --local        Install from the checkout this script sits in. Fails if
                 there is no awsconfd next to install.sh.
  --modify-path  If the install directory is not on PATH, append it to
                 ~/.bashrc (or ~/.zshrc). Same as MODIFY_PATH=1.
  -h, --help     Show this help.

Environment variables:
  REPO          Repository URL (default: https://github.com/GingerGraham/awsconfd)
  BRANCH        Branch to download from (default: main)
  INSTALL_DIR   Install directory (default: ~/.local/bin)
  MODIFY_PATH   Set to 1 for the same effect as --modify-path

USAGE
    # Outside the heredoc so the scanner marker isn't printed by --help.
    echo "When piping from curl, pass flags with: curl -fsSL <url> | bash -s -- --modify-path" # pattern-scan:ignore -- help text for the documented curl|bash install; printed, never executed
}

main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --local) REQUIRE_LOCAL=1; shift ;;
            --modify-path) MODIFY_PATH=1; shift ;;
            -h|--help) usage; return 0 ;;
            *)
                echo "ERROR: unknown option: $1" >&2
                usage >&2
                return 2
                ;;
        esac
    done

    echo "awsconfd installer"
    echo "Installer version: $INSTALLER_VERSION"
    echo "Repository: $REPO"
    echo "Branch: $BRANCH"
    echo "Install directory: $INSTALL_DIR"
    echo ""

    # Create install directory if needed
    mkdir -p "$INSTALL_DIR"

    # Stage source files in a temp directory. Prefer local checkout source
    # when this installer is run from a cloned repo; otherwise download.
    tmpdir=$(mktemp -d)
    trap 'rm -rf "${tmpdir:-}"' EXIT

    local source_mode="remote"
    local source_desc=""
    local source_script="$tmpdir/awsconfd"
    local source_checksum="$tmpdir/awsconfd.sha256"
    local installer_path="${BASH_SOURCE[0]:-}"

    if [[ -n "$installer_path" && -f "$installer_path" ]]; then
        local installer_dir
        installer_dir=$(cd "$(dirname "$installer_path")" && pwd -P)
        if [[ -f "$installer_dir/awsconfd" ]]; then
            source_mode="local"
            source_desc="$installer_dir/awsconfd"
            cp "$installer_dir/awsconfd" "$source_script"
            if [[ -f "$installer_dir/awsconfd.sha256" ]]; then
                cp "$installer_dir/awsconfd.sha256" "$source_checksum"
            fi
        fi
    fi

    if [[ $REQUIRE_LOCAL -eq 1 && "$source_mode" != "local" ]]; then
        echo "ERROR: --local needs a checkout: no awsconfd found next to install.sh" >&2
        echo "  Run ./install.sh --local from a clone of the repository." >&2
        exit 1
    fi

    local script_url="${REPO//.git/}/raw/$BRANCH/awsconfd"
    local checksum_url="${REPO//.git/}/raw/$BRANCH/awsconfd.sha256"
    if [[ "$source_mode" == "local" ]]; then
        echo "Source mode: local checkout"
        echo "  from: $source_desc"
    else
        echo "Source mode: remote download"
        echo "Downloading awsconfd..."

        # Detect which download tool to use
        local download_cmd
        if command -v curl >/dev/null 2>&1; then
            download_cmd="curl -fsSL -H Cache-Control:no-cache -H Pragma:no-cache"
        elif command -v wget >/dev/null 2>&1; then
            download_cmd="wget -q -O- --header=Cache-Control:no-cache --header=Pragma:no-cache"
        else
            echo "ERROR: Neither curl nor wget found. Cannot download." >&2
            exit 1
        fi

        local cache_bust
        cache_bust=$(date +%s)
        local script_url_cb="${script_url}?_=${cache_bust}"
        local checksum_url_cb="${checksum_url}?_=${cache_bust}"

        echo "  from: $script_url"

        if ! $download_cmd "$script_url_cb" > "$source_script"; then
            echo "ERROR: Failed to download awsconfd" >&2
            exit 1
        fi

        if ! $download_cmd "$checksum_url_cb" > "$source_checksum"; then
            echo "WARNING: Could not verify checksum (checksum file not found)" >&2
        fi
    fi

    # Always compute the source file hash so we can compare/update even
    # when checksum metadata cannot be fetched.
    local actual
    actual=$($hash_cmd < "$source_script" | awk '{print $1}')

    # Download and verify checksum
    echo "Verifying checksum..."
    if [[ ! -f "$source_checksum" ]]; then
        echo "WARNING: Could not verify checksum (checksum file not found)" >&2
    else
        # Extract just the hash from the checksum file
        local expected
        expected=$(awk '{print $1}' "$source_checksum")

        if [[ "$expected" != "$actual" ]]; then
            echo "ERROR: Checksum mismatch!" >&2
            echo "  Expected: $expected" >&2
            echo "  Got:      $actual" >&2
            exit 1
        fi
        echo "  OK"
    fi

    local target="$INSTALL_DIR/awsconfd"
    local existing_hash=""
    if [[ -f "$target" ]]; then
        existing_hash=$($hash_cmd < "$target" | awk '{print $1}')
        if [[ "$existing_hash" == "$actual" ]]; then
            echo "Existing installation already matches installer source. Reinstalling to ensure permissions and freshness."
        else
            echo "Existing installation differs from installer source. Updating now."
        fi
    else
        echo "No existing installation found. Installing new binary."
    fi

    # Install
    echo "Installing..."
    chmod +x "$source_script"
    local target_tmp
    target_tmp=$(mktemp "$INSTALL_DIR/.awsconfd.XXXXXX")
    cp "$source_script" "$target_tmp"
    chmod 0755 "$target_tmp"
    mv -f "$target_tmp" "$target"

    echo "Installed to: $target"
    echo ""

    # Check if INSTALL_DIR is in PATH
    # Exact match on a whole PATH entry, not a substring.
    local on_path=0
    case ":${PATH}:" in
        *":${INSTALL_DIR}:"*) on_path=1 ;;
    esac
    if [[ $on_path -eq 0 ]]; then
        echo "NOTE: $INSTALL_DIR is not in your PATH"
        echo ""
        echo "Add it to your shell config:"
        echo "  export PATH=\"\$PATH:$INSTALL_DIR\""
        echo ""
        if [[ ${MODIFY_PATH:-0} == "1" ]]; then
            # Appended, never prepended: a directory any user-level installer
            # can write to must not sit ahead of /usr/bin.
            if [[ -f $HOME/.bashrc ]]; then
                echo "export PATH=\"\$PATH:$INSTALL_DIR\"" >> "$HOME/.bashrc"
                echo "Added to ~/.bashrc"
            elif [[ -f $HOME/.zshrc ]]; then
                echo "export PATH=\"\$PATH:$INSTALL_DIR\"" >> "$HOME/.zshrc"
                echo "Added to ~/.zshrc"
            fi
        fi
    fi

    # Verify installation
    echo ""
    echo "Verifying installation..."
    if "$target" --version; then
        echo ""
        echo "Installation complete!"
        echo "Next steps:"
        echo "  1. Run: awsconfd init"
        echo "  2. Create fragments in ~/.aws/config.d/"
        echo "  3. Run: awsconfd build"
        echo "  4. Install watcher: awsconfd watch --install"
    else
        echo "ERROR: Installation verification failed" >&2
        exit 1
    fi
}

main "$@"
