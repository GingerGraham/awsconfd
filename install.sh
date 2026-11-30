#!/bin/bash
# awsconfd install script
# Safely downloads awsconfd, verifies checksum, and installs to ~/.local/bin

set -euo pipefail

readonly INSTALLER_VERSION="1.1.0"
REPO="${REPO:-https://github.com/GingerGraham/awsconfd}"
# Which version to install (remote installs only). In order of precedence:
# --ref, AWSCONFD_REF, BRANCH (kept for compatibility), else the latest release.
AWSCONFD_REF="${AWSCONFD_REF:-}"
BRANCH="${BRANCH:-}"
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

# True when $1 looks like a git tag or branch name we are willing to put in a URL.
valid_ref() {
    case "$1" in
        ""|-*|*..*) return 1 ;;
    esac
    case "$1" in
        *[!A-Za-z0-9._/-]*) return 1 ;;
    esac
    return 0
}

# Prints the ref to install. $1 is the download command.
#   1. --ref / AWSCONFD_REF
#   2. BRANCH (compatibility)
#   3. the latest GitHub release of REPO
resolve_ref() {
    local download_cmd="$1" ref=""
    if [[ -n $AWSCONFD_REF ]]; then
        ref="$AWSCONFD_REF"
    elif [[ -n $BRANCH ]]; then
        ref="$BRANCH"
    fi
    if [[ -n $ref ]]; then
        if ! valid_ref "$ref"; then
            echo "ERROR: invalid ref: $ref" >&2
            return 1
        fi
        printf '%s\n' "$ref"
        return 0
    fi

    # The latest release needs the owner/repo, which we can only derive from
    # a github.com URL.
    local slug="${REPO%.git}"
    slug="${slug%/}"
    case "$slug" in
        https://github.com/*/*) slug="${slug#https://github.com/}" ;;
        *)
            echo "ERROR: REPO is not a https://github.com/ URL, so the latest release can't be looked up" >&2
            echo "  Set AWSCONFD_REF to the tag or branch to install." >&2
            return 1
            ;;
    esac

    local json tag
    if ! json=$($download_cmd "https://api.github.com/repos/${slug}/releases/latest"); then
        echo "ERROR: could not look up the latest release of ${slug}" >&2
        echo "  Set AWSCONFD_REF=main to install the development branch." >&2
        return 1
    fi
    tag="$(printf '%s\n' "$json" | sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)"
    if [[ -z $tag ]] || ! valid_ref "$tag"; then
        echo "ERROR: could not read a release tag for ${slug}" >&2
        echo "  Set AWSCONFD_REF=main to install the development branch." >&2
        return 1
    fi
    printf '%s\n' "$tag"
}

usage() {
    cat <<'USAGE'
Usage: install.sh [--local] [--ref REF] [--modify-path] [-h|--help]

  --local        Install from the checkout this script sits in. Fails if
                 there is no awsconfd next to install.sh.
  --ref REF      Install this tag or branch instead of the latest release,
                 for example --ref main for the development branch.
                 Same as AWSCONFD_REF=REF.
  --modify-path  If the install directory is not on PATH, append it to
                 ~/.bashrc (or ~/.zshrc). Same as MODIFY_PATH=1.
  -h, --help     Show this help.

Environment variables:
  REPO          Repository URL (default: https://github.com/GingerGraham/awsconfd)
  AWSCONFD_REF  Tag or branch to install (default: the latest release)
  BRANCH        Older spelling of AWSCONFD_REF, still honoured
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
            --ref)
                if [[ $# -lt 2 || -z $2 ]]; then
                    echo "ERROR: --ref needs a value (a tag or branch)" >&2
                    return 2
                fi
                AWSCONFD_REF="$2"
                shift 2
                ;;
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

    if [[ "$source_mode" == "local" ]]; then
        echo "Source mode: local checkout"
        echo "  from: $source_desc"
    else
        echo "Source mode: remote download"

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

        local ref
        ref=$(resolve_ref "$download_cmd") || exit 1
        echo "Installing ref: $ref"

        local base_url="${REPO%.git}"
        base_url="${base_url%/}"
        local script_url="${base_url}/raw/${ref}/awsconfd"
        local checksum_url="${base_url}/raw/${ref}/awsconfd.sha256"

        local cache_bust
        cache_bust=$(date +%s)
        local script_url_cb="${script_url}?_=${cache_bust}"
        local checksum_url_cb="${checksum_url}?_=${cache_bust}"

        echo "Downloading awsconfd..."
        echo "  from: $script_url"

        if ! $download_cmd "$script_url_cb" > "$source_script"; then
            echo "ERROR: Failed to download awsconfd (ref: $ref)" >&2
            exit 1
        fi

        # The checksum is published with every release and kept true on every
        # commit, so for a remote install a missing one is an error, not a
        # warning. It guards against a corrupted transfer; it isn't a signature.
        if ! $download_cmd "$checksum_url_cb" > "$source_checksum"; then
            echo "ERROR: Could not download awsconfd.sha256 (ref: $ref); refusing to install unverified code" >&2
            exit 1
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
