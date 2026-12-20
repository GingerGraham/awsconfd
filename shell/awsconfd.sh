# shellcheck shell=bash
# shell/awsconfd.sh — workbench integration for awsconfd.
#
# Sourced by workbench-core's loader into every interactive bash and zsh
# (register.shell, tier: tools). Standalone installs never load this file;
# they use `eval "$(awsconfd hook bash)"` in their rc file instead.
#
# Rules this file must keep (dev/workbench-patterns.md §4): bash 3.2 and zsh
# safe, nothing on stderr at shell start, no `cd`/`ls` (aliases can be
# baked in), no install-* calls, no network.

# This file is <module>/current/shell/awsconfd.sh. Trim two path components
# to reach the module root - parameter expansion only, no cd and no
# subshell - so the path keeps going through "current" and follows every
# update. ${BASH_SOURCE[0]:-$0}: bash sets BASH_SOURCE; zsh sets $0 to the
# sourced file at top level.
_awsconfd_wb_bin="${BASH_SOURCE[0]:-$0}"
_awsconfd_wb_bin="${_awsconfd_wb_bin%/*}"
_awsconfd_wb_bin="${_awsconfd_wb_bin%/*}/awsconfd"

# Run workbench's copy. A command named awsconfd elsewhere on PATH (a
# standalone install.sh copy) is shadowed in interactive shells only;
# scripts and cron still get PATH's.
awsconfd() {
    "${_awsconfd_wb_bin}" "$@"
}

# Prompt-time rebuild check: the same code `awsconfd hook <shell>` prints for
# standalone users. Safe to run twice - the hook deduplicates itself - so an
# old eval line left in the user's rc file is harmless.
# AWSCONFD_HOOK_DISABLE (see shell/overrides.sh) is checked at every prompt.
case "${WORKBENCH_SHELL:-}" in
    bash|zsh)
        if [ -x "${_awsconfd_wb_bin}" ]; then
            eval "$("${_awsconfd_wb_bin}" hook "${WORKBENCH_SHELL}" 2>/dev/null)"
        fi
        ;;
esac

# Fragment names for enable/disable: disable offers enabled fragments,
# enable offers disabled ones. Local glob only - this runs on every TAB.
_awsconfd_complete_fragments() {
    local want="$1" d f base
    d="${AWSCONFD_CONFIG_DIR:-}"
    if [ -z "${d}" ]; then
        d="${AWS_CONFIG_FILE:-${HOME}/.aws/config}"
        d="${d%/*}/config.d"
    fi
    [ -d "${d}" ] || return 0
    if [ -n "${ZSH_VERSION:-}" ]; then
        # zsh errors on a glob that matches nothing; scoped to this function.
        setopt localoptions nullglob
    fi
    for f in "${d}"/*.conf "${d}"/*.conf.disabled; do
        [ -e "${f}" ] || continue
        base="${f##*/}"
        case "${want}:${base}" in
            disable:*.conf)
                printf '%s\n' "${base%.conf}"
                ;;
            enable:*.conf.disabled)
                base="${base%.disabled}"
                printf '%s\n' "${base%.conf}"
                ;;
        esac
    done
}

# workbench calls: <provider> <index> <command> <word1> <word2> ...
# <index> is the position of the word being completed; 0 is the command.
_awsconfd_complete() {
    local index="$1"
    shift 2
    if [ "${index}" -eq 1 ]; then
        printf '%s\t%s\n' \
            build "rebuild ~/.aws/config from config.d" \
            capture "copy edits made outside awsconfd into fragments" \
            init "set up config.d" \
            status "show what's built and what's stale" \
            list "list fragments" \
            add-sso "add an sso-session" \
            add-profile "add a profile" \
            apply "apply a spec file" \
            migrate "move a legacy tree to the 3-digit layout" \
            doctor "validate fragments" \
            enable "enable a fragment" \
            disable "disable a fragment" \
            watch "install or remove the watcher" \
            hook "print the prompt hook" \
            self-update "update awsconfd" \
            uninstall "remove the watcher"
        return 0
    fi
    case "${1:-}" in
        hook)
            [ "${index}" -eq 2 ] && printf '%s\n' bash zsh
            ;;
        enable|disable)
            [ "${index}" -eq 2 ] && _awsconfd_complete_fragments "$1"
            ;;
        watch)
            printf '%s\n' --install --uninstall --status --with-timer --interval
            ;;
        migrate)
            printf '%s\n' --check --dry-run --yes
            ;;
        apply)
            # After --spec, hand the word to the shell's file-name completion.
            local prev="" i=1 w
            for w in "$@"; do
                [ "${i}" -eq "${index}" ] && break
                prev="${w}"
                i=$((i + 1))
            done
            if [ "${prev}" = "--spec" ]; then
                printf '%s\n' @files
            else
                printf '%s\n' --spec --force --force-modern-layout --dry-run --strict
            fi
            ;;
        doctor)
            printf '%s\n' --fix
            ;;
        self-update)
            printf '%s\n' --check --ref --dry-run
            ;;
        capture)
            local prev="" i=1 w
            for w in "$@"; do
                [ "${i}" -eq "${index}" ] && break
                prev="${w}"
                i=$((i + 1))
            done
            if [ "${prev}" = "--prefer" ]; then
                printf '%s\n' live fragments
            else
                printf '%s\n' --accept-removals --prefer --dry-run
            fi
            ;;
    esac
    return 0
}

if command -v workbench_complete >/dev/null 2>&1; then
    workbench_complete _awsconfd_complete awsconfd
fi
