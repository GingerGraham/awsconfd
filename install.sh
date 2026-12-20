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

# >>> shared: release download and verify >>>
# This block is kept byte-identical in awsconfd and install.sh, and
# tests/run-tests.sh fails if the two copies differ. Neither file sources the
# other: install.sh runs before any awsconfd exists, and awsconfd must work
# without install.sh. Errors go to stderr as plain "ERROR:" lines.

# True when $1 is a tag or branch name that is safe to put in a URL.
_valid_ref() {
    case "$1" in
        ""|-*|*..*) return 1 ;;
    esac
    case "$1" in
        *[!A-Za-z0-9._/-]*) return 1 ;;
    esac
    return 0
}

# Writes the body at URL $1 to stdout, with curl, or wget when there is no
# curl. Asks caches along the way for a fresh copy.
_fetch_url() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL -H Cache-Control:no-cache -H Pragma:no-cache "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -O- --header=Cache-Control:no-cache --header=Pragma:no-cache "$1"
    else
        printf 'ERROR: neither curl nor wget found, so nothing can be downloaded\n' >&2
        return 1
    fi
}

# Prints the SHA-256 of file $1, with sha256sum, or shasum on stock macOS.
_sha256_of() {
    local sum
    if command -v sha256sum >/dev/null 2>&1; then
        sum="$(sha256sum < "$1")" || return 1
    elif command -v shasum >/dev/null 2>&1; then
        sum="$(shasum -a 256 < "$1")" || return 1
    else
        printf 'ERROR: neither sha256sum nor shasum found, so the checksum cannot be verified\n' >&2
        return 1
    fi
    printf '%s\n' "${sum%% *}"
}

# Prints the tag of the latest GitHub release of repository URL $1, which
# must be https://github.com/OWNER/NAME.
_latest_release_tag() {
    local slug="${1%.git}" json tag
    slug="${slug%/}"
    case "$slug" in
        https://github.com/*/*) slug="${slug#https://github.com/}" ;;
        *)
            printf 'ERROR: %s is not a https://github.com/ URL, so its latest release cannot be looked up\n' "$1" >&2
            return 1
            ;;
    esac
    if ! json="$(_fetch_url "https://api.github.com/repos/${slug}/releases/latest")"; then
        printf 'ERROR: could not look up the latest release of %s\n' "$slug" >&2
        return 1
    fi
    # awk, not head: head can exit early and fail the pipe under pipefail.
    tag="$(printf '%s\n' "$json" | sed -n 's/^[[:space:]]*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | awk 'NR == 1')"
    if [[ -z $tag ]] || ! _valid_ref "$tag"; then
        printf 'ERROR: could not read a release tag for %s\n' "$slug" >&2
        return 1
    fi
    printf '%s\n' "$tag"
}

# Downloads awsconfd and awsconfd.sha256 at ref $2 of repository URL $1 into
# directory $3, and checks the script against the checksum. The checksum
# guards against a corrupt or cut-off download. It is not a signature: both
# files come from the same place.
_fetch_verified() {
    local repo="$1" ref="$2" dir="$3"
    local base expected actual cache_bust
    base="${repo%.git}"
    base="${base%/}/raw/${ref}"
    cache_bust="$(date +%s)"
    if ! _fetch_url "${base}/awsconfd?_=${cache_bust}" > "${dir}/awsconfd"; then
        printf 'ERROR: could not download awsconfd (ref: %s)\n' "$ref" >&2
        return 1
    fi
    # Published with every release and kept true on every commit, so a
    # missing one is an error, not a warning.
    if ! _fetch_url "${base}/awsconfd.sha256?_=${cache_bust}" > "${dir}/awsconfd.sha256"; then
        printf 'ERROR: could not download awsconfd.sha256 (ref: %s); refusing to install unverified code\n' "$ref" >&2
        return 1
    fi
    expected="$(awk 'NR == 1 {print $1}' "${dir}/awsconfd.sha256")"
    actual="$(_sha256_of "${dir}/awsconfd")" || return 1
    if [[ $expected != "$actual" ]]; then
        printf 'ERROR: Checksum mismatch for awsconfd (ref: %s)\n' "$ref" >&2
        printf '  Expected: %s\n' "$expected" >&2
        printf '  Got:      %s\n' "$actual" >&2
        return 1
    fi
    return 0
}
# <<< shared: release download and verify <<<

# Prints the ref to install.
#   1. --ref / AWSCONFD_REF
#   2. BRANCH (compatibility)
#   3. the latest GitHub release of REPO
resolve_ref() {
    local ref=""
    if [[ -n $AWSCONFD_REF ]]; then
        ref="$AWSCONFD_REF"
    elif [[ -n $BRANCH ]]; then
        ref="$BRANCH"
    fi
    if [[ -n $ref ]]; then
        if ! _valid_ref "$ref"; then
            echo "ERROR: invalid ref: $ref" >&2
            return 1
        fi
        printf '%s\n' "$ref"
        return 0
    fi

    if ! ref="$(_latest_release_tag "$REPO")"; then
        echo "  Set AWSCONFD_REF to the tag or branch to install (AWSCONFD_REF=main for the development branch)." >&2
        return 1
    fi
    printf '%s\n' "$ref"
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

        local ref
        ref=$(resolve_ref) || exit 1
        echo "Installing ref: $ref"

        local base_url="${REPO%.git}"
        base_url="${base_url%/}"
        echo "Downloading awsconfd and verifying its checksum..."
        echo "  from: ${base_url}/raw/${ref}/awsconfd"
        # Downloads into $tmpdir as awsconfd and awsconfd.sha256 ($source_script
        # and $source_checksum), and refuses a missing or mismatched checksum.
        if ! _fetch_verified "$REPO" "$ref" "$tmpdir"; then
            exit 1
        fi
        echo "  OK"
    fi

    local actual
    actual=$(_sha256_of "$source_script") || exit 1

    # A local checkout is verified here; a remote download already was.
    if [[ "$source_mode" == "local" ]]; then
        echo "Verifying checksum..."
        if [[ ! -f "$source_checksum" ]]; then
            echo "WARNING: Could not verify checksum (checksum file not found)" >&2
        else
            local expected
            expected=$(awk 'NR == 1 {print $1}' "$source_checksum")
            if [[ "$expected" != "$actual" ]]; then
                echo "ERROR: Checksum mismatch!" >&2
                echo "  Expected: $expected" >&2
                echo "  Got:      $actual" >&2
                exit 1
            fi
            echo "  OK"
        fi
    fi

    local target="$INSTALL_DIR/awsconfd"
    local existing_hash=""
    if [[ -f "$target" ]]; then
        existing_hash=$(_sha256_of "$target") || exit 1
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
